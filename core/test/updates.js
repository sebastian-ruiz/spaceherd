// Runs the updater against a local copy of GitHub's release list, with a key
// made for the test:  zig build live && node test/updates.js
// On macOS it replaces a small app of its own; on Linux apt is a stand-in.
const { spawn, execFileSync } = require('child_process');
const crypto = require('crypto');
const fs = require('fs');
const http = require('http');
const os = require('os');
const path = require('path');
const { sign } = require('../../src/main/update-signature');

const mac = process.platform === 'darwin';
const suffix = mac ? '-mac.zip' : `-linux-${process.arch === 'arm64' ? 'arm64' : 'amd64'}.deb`;
const { publicKey, privateKey } = crypto.generateKeyPairSync('ed25519');
const UPDATE_KEY = publicKey.export({ type: 'spki', format: 'der' }).subarray(-32).toString('base64');
const root = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'cu-')));
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
const read = (f) => { try { return fs.readFileSync(f, 'utf8').trim(); } catch { return ''; } };
const write = (f, text, mode) => { fs.mkdirSync(path.dirname(f), { recursive: true }); fs.writeFileSync(f, text, { mode }); };

let failed = 0;
function check(name, ok, detail) {
  if (!ok) failed++;
  console.log(`${ok ? 'ok    ' : 'FAIL  '}${name}${ok ? '' : `  ${JSON.stringify(detail)}`}`);
}

// An app that notes its version when it starts, or what apt would install.
function program(dir, version) {
  const note = `echo ${version} >> '${dir}/started'`;
  if (!mac) return `#!/bin/sh\n# ${version}\n${note}\n`;
  const app = path.join(dir, `build-${version}`, 'Fake.app');
  write(path.join(app, 'Contents/MacOS/Fake'), `#!/bin/sh\n${note}\n`, 0o755);
  write(path.join(app, 'Contents/Resources/version'), version);
  write(path.join(app, 'Contents/Info.plist'), `<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleExecutable</key><string>Fake</string><key>CFBundleIdentifier</key><string>test.spaceherd.fake</string><key>CFBundlePackageType</key><string>APPL</string><key>LSUIElement</key><true/></dict></plist>`);
  execFileSync('codesign', ['--force', '--sign', '-', app], { stdio: 'ignore' });
  return app;
}

/// One spaceherd with its own release server.
async function scenario(name, { config = {}, releases, target }, steps) {
  const dir = path.join(root, name.replace(/\W+/g, '-'));
  const p = (...x) => path.join(dir, ...x);
  for (const d of ['home/.config/spaceherd', 'bin', 'apps', 'tmp']) fs.mkdirSync(p(d), { recursive: true });
  write(p('home/.config/spaceherd/config.json'), JSON.stringify({ machines: [], ...config }));
  write(p('bin/shell'), '#!/bin/sh\nexec /bin/sh -c "$2"\n', 0o755);
  write(p('bin/pkexec'), `#!/bin/sh\necho "$@" > '${p('pkexec')}'\n[ -e '${p('refuse')}' ] && exit 126\nfor f; do :; done\ncp "$f" '${p('apps/app')}'; chmod +x '${p('apps/app')}'\n`, 0o755);

  const files = {}, list = [];
  const server = http.createServer((q, s) => {
    if (q.url === '/releases') return s.end(JSON.stringify(list));
    const body = files[q.url];
    s.statusCode = body ? 200 : 404;
    s.end(body);
  });
  await new Promise((r) => server.listen(0, '127.0.0.1', r));
  const base = `http://127.0.0.1:${server.address().port}`;
  for (const r of releases) {
    const file = `Spaceherd-${r.version}${suffix}`;
    let body = program(dir, r.version);
    if (mac) {
      execFileSync('ditto', ['-c', '-k', '--keepParent', body, p('zip')]);
      body = fs.readFileSync(p('zip'));
    }
    const sha512 = crypto.createHash('sha512').update(body).digest('base64');
    files[`/${r.version}/${file}`] = r.change ? Buffer.concat([Buffer.from(body), Buffer.from('x')]) : body;
    files[`/${r.version}/${file}.sig`] = sign({ version: r.signedAs || r.version, name: file, sha512 }, privateKey) + '\n';
    const assets = [file, ...(r.unsigned ? [] : [`${file}.sig`])];
    list.push({ tag_name: (r.tag || 'native-v') + r.version, draft: !!r.draft, prerelease: true, assets: assets.map((n) => ({ name: n, browser_download_url: `${base}/${r.version}/${n}` })) });
  }
  const installed = p(mac ? 'apps/Fake.app' : 'apps/app');
  if (mac) execFileSync('ditto', [program(dir, '1.2.0'), installed]);
  else write(installed, program(dir, '1.2.0'), 0o755);

  const events = [];
  const child = spawn(path.join(__dirname, '..', 'zig-out', 'bin', 'core-live'), {
    env: { HOME: p('home'), USER: 'test', SHELL: p('bin/shell'), PATH: `${p('bin')}:/usr/bin:/bin:/usr/sbin:/sbin`, TMPDIR: p('tmp'), SPACEHERD_SOCKET_DIR: p('tmp'), UPDATE_URL: `${base}/releases`, UPDATE_KEY },
  });
  let buf = '', log = '';
  child.stdout.on('data', (d) => {
    buf += d;
    for (let i; (i = buf.indexOf('\n')) >= 0; buf = buf.slice(i + 1)) {
      const e = JSON.parse(buf.slice(0, i));
      if (/^update|quit|notify/.test(e.event)) events.push(e);
      if (e.event === 'quit') t.send('quit');
    }
  });
  child.stderr.on('data', (d) => (log += d));
  const ended = new Promise((r) => child.on('exit', r));
  const t = {
    p, events, server, files,
    send: (s) => child.stdin.write(s + '\n'),
    log: () => log,
    version: () => (mac ? read(path.join(installed, 'Contents/Resources/version')) : read(installed).match(/# (.*)/)?.[1]),
    left: () => fs.readdirSync(p('tmp')).filter((f) => f.startsWith('spaceherd-update')).concat(fs.readdirSync(p('apps')).filter((f) => f.includes('.old'))),
    async wait(test, ms = 15000) {
      const seen = typeof test === 'string' ? () => events.some((e) => e.status === test || e.event === test) : test;
      for (const end = Date.now() + ms; Date.now() < end; await sleep(20)) if (seen()) return true;
      return false;
    },
    async end() { if (child.exitCode === null) t.send('quit'); await ended; },
    ended,
  };
  t.send(`updates ${target || installed}`);
  try {
    await steps(t, (what, ok, detail) => check(`${name}: ${what}`, ok, detail ?? { events, log }));
  } finally {
    await t.end();
    server.close();
  }
}
const statuses = (t) => t.events.filter((e) => e.event === 'update').map((e) => e.status).join(' ');
const last = (t) => t.events.filter((e) => e.event === 'update_message').at(-1) || {};

(async () => {
  await Promise.all([
    scenario('from the menu', { releases: [{ version: '1.10.0' }, { version: '1.9.0' }, { version: '9.0.0', tag: 'v' }, { version: '8.0.0', draft: true }, { version: '7.0.0', unsigned: true }] }, async (t, ok) => {
      ok('a new version only shows in the menu', await t.wait('available') && statuses(t) === 'available' && t.events[0].version === '1.10.0');
      t.send('check');
      ok('choosing it downloads it and offers to restart', await t.wait('update_message') && statuses(t) === 'available checking downloading ready' && last(t).restart === true);
      ok('nothing is replaced yet', t.version() === '1.2.0', t.version());
      t.send('restart');
      ok('restarting ends the app', await t.wait('quit'));
      await t.end();
      ok('the new version is in place', t.version() === '1.10.0', t.version());
      ok('and starts', await t.wait(() => read(t.p('started')) === '1.10.0'), read(t.p('started')));
      ok('nothing is left behind', t.left().length === 0, t.left());
    }),
    scenario('automatic', { config: { updates: 'auto' }, releases: [{ version: '2.0.0' }] }, async (t, ok) => {
      ok('it downloads by itself and notifies once', await t.wait('notify') && statuses(t) === 'downloading ready' && !t.events.some((e) => e.event === 'update_message'));
      await t.end();
      const now = mac ? '2.0.0' : '1.2.0'; // apt needs a password
      ok(mac ? 'quitting installs it' : 'quitting leaves it', t.version() === now, t.version());
      await sleep(300);
      ok('without starting it', read(t.p('started')) === '', read(t.p('started')));
      ok('nothing is left behind', t.left().length === 0, t.left());
    }),
    scenario('off', { config: { updates: 'off' }, releases: [{ version: '2.0.0' }] }, async (t, ok) => {
      await sleep(1500);
      ok('it never looks', t.events.length === 0);
      t.send('check');
      ok('but the menu does', await t.wait('ready'));
    }),
    scenario('up to date', { releases: [{ version: '1.2.0' }, { version: '1.1.9' }] }, async (t, ok) => {
      await sleep(1000);
      t.send('check');
      ok('it says so', await t.wait('update_message') && last(t).text === 'Spaceherd 1.2.0 is the latest version.');
    }),
    scenario('a changed file', { releases: [{ version: '2.0.0', change: true }] }, async (t, ok) => {
      t.send('check');
      ok('is refused', await t.wait('update_message') && /signature/.test(last(t).detail) && !last(t).restart && statuses(t).endsWith('idle'));
      await t.end();
      ok('nothing changed', t.version() === '1.2.0' && t.left().length === 0, [t.version(), t.left()]);
    }),
    scenario('an old file as a new version', { releases: [{ version: '2.0.0', signedAs: '1.0.0' }] }, async (t, ok) => {
      t.send('check');
      ok('is refused', await t.wait('update_message') && /signature/.test(last(t).detail));
    }),
    scenario('no connection', { releases: [{ version: '2.0.0' }] }, async (t, ok) => {
      await t.wait('available');
      t.server.close();
      t.server.closeAllConnections();
      t.send('check');
      ok('it says so', await t.wait('update_message') && last(t).text === 'Could not check for updates.' && /curl/.test(last(t).detail));
    }),
    mac
      ? scenario('opened from the .dmg', { releases: [{ version: '2.0.0' }], target: '/Volumes/Spaceherd/Spaceherd.app' }, async (t, ok) => {
        t.send('check');
        ok('it says to move the app', await t.wait('update_message') && /Applications/.test(last(t).detail) && statuses(t).endsWith('idle'));
      })
      : scenario('password refused', { releases: [{ version: '2.0.0' }] }, async (t, ok) => {
        write(t.p('refuse'), '');
        t.send('check');
        await t.wait('ready');
        t.send('restart');
        await t.wait(() => read(t.p('pkexec')) !== '');
        await sleep(300);
        ok('the app stays open', !t.events.some((e) => e.event === 'quit') && t.version() === '1.2.0');
        fs.rmSync(t.p('refuse'));
        t.send('restart');
        ok('and it can be tried again', await t.wait('quit') && /apt-get install -y .*2\.0\.0-linux-\w+\.deb$/.test(read(t.p('pkexec'))), read(t.p('pkexec')));
      }),
  ]);
  fs.rmSync(root, { recursive: true, force: true });
  console.log(failed ? `${failed} failed` : 'all passed');
  process.exit(failed ? 1 : 0);
})();
