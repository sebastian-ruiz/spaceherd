// Runs the core against a throwaway herdr, with stand-ins for ssh and VS Code:
//   zig build live && node test/live.js
// Everything lives in a temporary folder with its own HOME, herdr servers and
// ports; your own herdr and spaceherd aren't touched. LIVE_DIR sets where the
// folder goes (its path must be short: it holds unix sockets).
const { spawn, execFileSync } = require('child_process');
const fs = require('fs');
const http = require('http');
const net = require('net');
const path = require('path');

const root = fs.mkdtempSync(path.join(process.env.LIVE_DIR || '/tmp', 'cl-'));
const p = (...x) => path.join(root, ...x);
const real = (name) => execFileSync('/bin/sh', ['-c', `command -v ${name}`], { encoding: 'utf8' }).trim();
const HERDR = real('herdr');
const NODE = process.execPath;
const write = (file, text, mode) => { fs.mkdirSync(path.dirname(file), { recursive: true }); fs.writeFileSync(file, text, { mode }); };

// l is this computer, r the SSH machine.
for (const d of ['l/proj', 'l/other', 'r/remote-proj', 'bin', 'fake', 's']) fs.mkdirSync(p(d), { recursive: true });
for (const h of ['l', 'r']) write(p(h, '.config/herdr/config.toml'), 'onboarding = false\n[ui]\ncopy_on_select = false\n[ui.sound]\nenabled = false\n');
for (const h of ['l', 'r']) write(p(h, '.zshrc'), '# test\n');

// The login shell that PATH is read from.
write(p('bin/loginshell'), '#!/bin/sh\necho "welcome"\nexec /bin/sh -c "$2"\n', 0o755);
// `herdr machine list` gives a machine that never answers.
write(p('bin/herdr'), `#!/bin/sh
if [ "$1 $2" = "machine list" ]; then echo '[{"label":"down box","target":"me@down","enabled":true,"session":"default"},{"label":"off","target":"off","enabled":false},{"label":"bad","target":"-oProxyCommand=x","enabled":true}]'; exit; fi
exec ${HERDR} "$@"\n`, 0o755);
// A VS Code server: 403 without its token, like the real one. It notes its pid
// once it has the port; a second start fails on it and exits.
write(p('bin/fakecode'), `#!${NODE}
const a = process.argv; const arg = (n) => a[a.indexOf(n) + 1];
const token = require('fs').readFileSync(arg('--connection-token-file'), 'utf8').trim();
setTimeout(() => require('http').createServer((q, s) => { s.statusCode = q.url.includes('tkn=' + token) ? 200 : 403; s.end('hi'); }).listen(+arg('--port'), '127.0.0.1', () => require('fs').appendFileSync('${p('servers')}', process.pid + '\\n')), 700);
`, 0o755);
// The download: a zip or tar with \`code\` in it, as from code.visualstudio.com.
write(p('fake/code'), fs.readFileSync(p('bin/fakecode'), 'utf8'), 0o755);
execFileSync('zip', ['-qj', p('fake/code.zip'), p('fake/code')]);
execFileSync('tar', ['-czf', p('fake/code.tgz'), '-C', p('fake'), 'code']);
write(p('bin/curl'), `#!/bin/sh
echo "$PWD: $*" >> '${p('curl.log')}'
f=code.tgz; ok=
while [ $# -gt 0 ]; do case "$1" in -o) out=$2; shift;; https://code.visualstudio.com/*) ok=1; case "$1" in *darwin*) f=code.zip;; esac;; esac; shift; done
[ -n "$ok" ] || exit 22 # herdr looks for updates with curl too
sleep 0.3; cp "${p('fake')}/$f" "$out"
`, 0o755);
write(p('bin/hostname'), '#!/bin/sh\necho RemoteBox.lan\n', 0o755);
// ssh: forwards ports and sockets itself and runs the command in r's HOME.
write(p('bin/ssh'), `#!${NODE}
const net = require('net'), fs = require('fs'), { spawn } = require('child_process');
const a = process.argv.slice(2); const cmd = a.pop(), target = a.pop();
fs.appendFileSync('${p('ssh.log')}', JSON.stringify([target, cmd]) + '\\n');
if (target !== 'me@remote') { console.error('ssh: connect to host ' + target + ': refused'); process.exit(255); }
const at = (s) => (/^[\\d.]+:\\d+$/.test(s) ? { port: +s.split(':')[1], host: '127.0.0.1' } : { path: s });
a.forEach((x, i) => {
  if (a[i - 1] !== '-L') return;
  const [, from, to] = x.match(/^((?:127[\\d.]+:\\d+)|[^:]+):(.*)$/);
  if (from[0] === '/') fs.rmSync(from, { force: true });
  net.createServer((c) => { const s = net.connect(at(to)); c.pipe(s).pipe(c); c.on('error', () => s.destroy()); s.on('error', () => c.destroy()); }).listen(at(from));
});
const env = { ...process.env, HOME: '${p('r')}', SHELL: '/bin/sh' }; delete env.XDG_CONFIG_HOME;
const c = spawn('/bin/sh', ['-c', cmd], { env, stdio: 'inherit', detached: true });
c.on('exit', (n) => process.exit(n ?? 1));
process.on('SIGTERM', () => { try { process.kill(-c.pid) } catch {} process.exit(143); });
`, 0o755);

const freePort = () => new Promise((r) => { const s = net.createServer().listen(0, '127.0.0.1', () => { const { port } = s.address(); s.close(() => r(port)); }); });
const base = { USER: 'test', LOGNAME: 'test', TERM: 'xterm-256color', PATH: `${p('bin')}:/usr/bin:/bin:/usr/sbin:/sbin`, SHELL: p('bin/loginshell') };
const herdrEnv = (h) => ({ ...base, SHELL: '/bin/sh', LANG: 'en_US.UTF-8', HOME: p(h), XDG_STATE_HOME: p(h, 'state') });
const herdr = (h, ...args) => execFileSync(HERDR, args, { env: herdrEnv(h), encoding: 'utf8' });
const sleep = (ms) => new Promise((r) => setTimeout(r, ms));

let core, events, log = '';
const children = [];
function start(env = {}) {
  events = [];
  // Without a locale, as from Finder.
  core = spawn(path.join(__dirname, '..', 'zig-out', 'bin', 'core-live'), { cwd: root, env: { ...base, HOME: p('l'), SPACEHERD_SOCKET_DIR: p('s'), ...env } });
  children.push(core);
  let buf = '';
  core.stdout.on('data', (d) => {
    buf += d;
    for (let i; (i = buf.indexOf('\n')) >= 0; buf = buf.slice(i + 1)) {
      const line = buf.slice(0, i);
      try { events.push(JSON.parse(line)); } catch { events.push({ event: 'text', text: line }); }
    }
  });
  core.stderr.on('data', (d) => (log += d));
}
const send = (line) => core.stdin.write(line + '\n');

let failed = 0;
const check = (name, ok, extra) => { console.log(`${ok ? 'ok  ' : 'FAIL'} ${name}${ok || extra === undefined ? '' : '\n     ' + JSON.stringify(extra).slice(0, 600)}`); if (!ok) failed++; };
// Waits for an event that matches, and drops everything up to it.
async function expect(name, match, ms = 8000) {
  const end = Date.now() + ms;
  while (Date.now() < end) {
    const i = events.findIndex((e) => Object.entries(match).every(([k, v]) => (v instanceof RegExp ? v.test(e[k]) : JSON.stringify(e[k]) === JSON.stringify(v))));
    if (i >= 0) { const e = events[i]; events.splice(0, i + 1); check(name, true); return e; }
    await sleep(20);
  }
  check(name, false, events);
  return {};
}
const status = (port, token) => new Promise((r) => http.get({ port, host: '127.0.0.1', path: '/?tkn=' + token }, (x) => { x.resume(); r(x.statusCode); }).on('error', () => r(0)));
const alive = (pid) => { try { process.kill(pid, 0); return true; } catch { return false; } };

(async () => {
  const [local, forward, remote] = [await freePort(), await freePort(), await freePort()];
  write(p('l/.config/spaceherd/config.json'), JSON.stringify({
    notifications: { system: 'always' },
    machines: [
      { id: 'local', type: 'local', hostnames: ['thismac'], vscodePort: local, codeCommand: 'fakecode' },
      { id: 'box', type: 'ssh', ssh: 'me@remote', hostnames: [], vscodePort: forward - 1000, remotePort: remote, codeCommand: 'missingcode' },
    ],
  }));
  for (const h of ['l', 'r']) children.push(spawn(HERDR, ['server'], { env: herdrEnv(h), cwd: root, stdio: 'ignore' }));
  for (const h of ['l', 'r']) for (let i = 0; i < 100 && !fs.existsSync(p(h, '.config/herdr/herdr.sock')); i++) await sleep(50);
  const create = (h, dir, label) => JSON.parse(herdr(h, 'workspace', 'create', '--cwd', p(h, dir), '--label', label)).result;
  const one = create('l', 'proj', 'one');
  const two = create('l', 'other', 'two');
  const far = create('r', 'remote-proj', 'far');
  const id = (w) => w.workspace.workspace_id;
  const pane = (w) => w.root_pane.pane_id;
  herdr('l', 'workspace', 'focus', id(one));

  start();
  send('env');
  const env = await expect('the login shell\'s PATH, and a UTF-8 locale', { LANG: 'en_US.UTF-8', PATH: base.PATH });
  check('no stray output from the login shell', !JSON.stringify(env).includes('welcome'));
  send('title thismac: one');
  await expect('settles on the space, closed', { event: 'title', title: 'one — local' });
  send(`drop ${fs.realpathSync(p('l/proj'))}/a b`);
  await expect('drops a file as a path in the pane\'s folder', { 0: "'a b' ", length: 1 });
  send('toggle');
  await expect('opens', { event: 'layout', open: true });
  const show = await expect('shows VS Code once its server answers', { event: 'show', key: `local:${id(one)}` });
  const token = fs.readFileSync(p('l/.config/spaceherd/vscode-token'), 'utf8').trim();
  check('with the folder and token', show.url === `http://127.0.0.1:${local}/?${new URLSearchParams({ folder: fs.realpathSync(p('l/proj')), tkn: token })}` || show.url === `http://127.0.0.1:${local}/?${new URLSearchParams({ folder: p('l/proj'), tkn: token })}`, show);
  check('the server answers with it', (await status(local, token)) === 200);
  const mode = (f) => (fs.statSync(p('l/.config/spaceherd', f)).mode & 0o777).toString(8);
  check('token and log are private', mode('vscode-token') === '600' && mode('serve-web.log') === '600');
  const ext = JSON.parse(fs.readFileSync(p('l/.vscode-server/extensions/extensions.json'), 'utf8'));
  check('the extension is installed and listed', ext.length === 1 && fs.existsSync(p('l/.vscode-server/extensions', ext[0].relativeLocation, 'extension.js')));

  herdr('l', 'workspace', 'focus', id(two));
  await expect('follows herdr to another space', { event: 'title', title: 'two — local' });
  herdr('l', 'workspace', 'focus', id(one));
  const back = await expect('and back to the live view', { event: 'show', key: `local:${id(one)}` });

  // As VS Code writes the URL when it opens a folder.
  const opened = `http://127.0.0.1:${local}/?folder=${p('l')}/x%20y%2Bz`, kept = `http://127.0.0.1:${local}/?${new URLSearchParams({ folder: `${p('l')}/x y+z`, tkn: token })}`;
  send(`view_moved local:${id(one)} ${back.url} ${opened}`);
  await expect('a folder opened in VS Code becomes the space\'s', { event: 'view_url', key: `local:${id(one)}`, url: kept });
  send(`view_moved local:${id(one)} ${back.url} http://127.0.0.1:${local}/?folder=/late`);
  send(`view_moved local:${id(one)} ${kept} http://127.0.0.1:${local}/?ew=true`);
  herdr('l', 'workspace', 'focus', id(two));
  await expect('it leaves that space', { event: 'title', title: 'two — local' });
  herdr('l', 'workspace', 'focus', id(one));
  await expect('and comes back to that folder', { event: 'show', key: `local:${id(one)}`, url: kept });

  // The real `spaceherd open`, as from a pane of the other space.
  write(p('l/other/a file.txt'), 'x');
  execFileSync(p('l/.config/spaceherd/bin/spaceherd'), ['open', p('l/other/a file.txt') + ':3'], { env: { ...herdrEnv('l'), HERDR_ENV: '1', HERDR_PANE_ID: pane(two), HERDR_WORKSPACE_ID: id(two), HERDR_SOCKET_PATH: p('l/.config/herdr/herdr.sock') }, cwd: p('l/other') });
  await expect('`spaceherd open` switches space and opens the file', { event: 'open_file', key: `local:${id(two)}`, target: /a file\.txt(:3)?$/ });

  herdr('l', 'pane', 'report-agent', pane(two), '--source', 'test', '--agent', 'claude', '--state', 'working');
  await sleep(1800);
  herdr('l', 'pane', 'report-agent', pane(two), '--source', 'test', '--agent', 'claude', '--state', 'blocked');
  await expect('a blocked agent notifies', { event: 'notify', title: /needs your input$/, body: 'two · local', workspace: id(two) });
  await expect('and counts in the badge', { event: 'badge', count: 1 });

  // The SSH machine, whose hostname and lack of `code` are learned over SSH.
  send('title RemoteBox: far');
  await expect('switches to the SSH machine', { event: 'title', title: 'far — box' });
  // herdr copies an image to the machine if its path is all there is in a paste.
  send("drop /pics/it's (1) é.png");
  await expect('a file dropped there is a paste of its own', { 0: "/pics/it\\'s\\ \\(1\\)\\ é.png", 1: ' ', length: 2 });
  send('toggle');
  const page = await expect('says `code` is missing there', { event: 'message', text: /`missingcode` isn't installed on me@remote/ });
  check('with a button', page.button?.link === 'spaceherd://download-code-cli', page);
  send('message_link spaceherd://download-code-cli');
  await expect('the button downloads it', { event: 'message', detail: /^Downloading VS Code's CLI on me@remote/ });
  const far1 = await expect('and VS Code shows, over the forwarded port', { event: 'show', key: `box:${id(far)}` }, 15000);
  const remoteToken = fs.readFileSync(p('r/.config/spaceherd/vscode-token'), 'utf8').trim();
  check('with the machine\'s own token', far1.url?.includes(`:${forward}/`) && far1.url.includes(remoteToken) && remoteToken !== token, far1);
  const farKept = `http://127.0.0.1:${forward}/?${new URLSearchParams({ folder: '/srv/other', tkn: remoteToken })}`;
  send(`view_moved box:${id(far)} ${far1.url} http://127.0.0.1:${forward}/?folder=/srv/other`);
  await expect('a folder opened in its VS Code becomes the space\'s too', { event: 'view_url', key: `box:${id(far)}`, url: farKept });
  check('and is saved', JSON.parse(fs.readFileSync(p('l/.config/spaceherd/state.json'), 'utf8')).pinnedFolders[`box:${id(far)}`] === '/srv/other');

  // The connection drops.
  const pids = execFileSync('/bin/sh', ['-c', `pgrep -f '${p('bin')}/[s]sh.*exec' || true`], { encoding: 'utf8' }).trim().split('\n').filter(Boolean).map(Number);
  check('one SSH connection is open', pids.length === 1, pids);
  for (const x of pids) process.kill(x);
  await sleep(3500);
  herdr('r', 'workspace', 'rename', id(far), 'renamed');
  send('title RemoteBox: renamed');
  check('reconnects by itself', (await status(forward, remoteToken)) === 200);
  events.length = 0;
  herdr('r', 'workspace', 'create', '--cwd', p('r'), '--label', 'new', '--focus');
  await expect('and follows herdr there again', { event: 'title', title: 'new — box' });

  send('code_command install');
  const added = await expect('installs `code` in shell files', { event: 'code_command', installed: true });
  check('on every machine, and says where it failed', /^local: added to .*\.zshrc\nbox: added to .*\.zshrc\ndown-box: failed \(ssh: connect/.test(added.result), added);
  const state = JSON.parse(fs.readFileSync(p('l/.config/spaceherd/state.json'), 'utf8'));
  check('saved machines keep their port; unsafe and disabled ones are ignored', JSON.stringify(Object.keys(state.machinePorts)) === '["down-box"]', state);
  check('the hostname is remembered', JSON.stringify(state.machineHostnames) === '{"box":["remotebox.lan"]}', state);

  const t = Date.now();
  send('quit');
  await expect('stops', { event: 'freed' }, 5000);
  check(`quickly (${Date.now() - t} ms)`, Date.now() - t < 1500);
  await sleep(300);
  const servers = fs.readFileSync(p('servers'), 'utf8').trim().split('\n').map(Number);
  check('VS Code\'s servers keep running', servers.length === 2 && servers.every(alive), servers);
  const left = execFileSync('/bin/sh', ['-c', `pgrep -f '${p('bin')}/[s]sh' || true`], { encoding: 'utf8' }).trim();
  check('no ssh is left behind', left === '', left);

  start({ LC_ALL: 'de_DE.UTF-8' });
  send('title thismac: two');
  await expect('a restart finds the running server at once', { event: 'show', key: `local:${id(two)}` }, 4000);
  check('without starting another', fs.readFileSync(p('servers'), 'utf8').trim().split('\n').length === 2);
  send('quit');
  await expect('stops again', { event: 'freed' });
  await sleep(200);
})().catch((err) => { console.log('FAIL', err); failed++; }).finally(() => {
  for (const h of ['l', 'r']) try { herdr(h, 'server', 'stop'); } catch {}
  for (const c of children) c.kill();
  try { for (const pid of fs.readFileSync(p('servers'), 'utf8').trim().split('\n')) process.kill(Number(pid)); } catch {}
  if (failed) console.log(`${failed} failed; files in ${root}\n${log.split('\n').slice(-25).join('\n')}`);
  else if (!process.env.LIVE_KEEP) fs.rmSync(root, { recursive: true, force: true });
  process.exit(failed ? 1 : 0);
});
