// Runs the same inputs through the Electron app's JavaScript and the Zig core
// and compares the results: zig build testcli && node test/compare.js
const { execFileSync } = require('child_process');
const path = require('path');
const Module = require('module');
const load = Module._load;
Module._load = (name, ...rest) => (name === 'electron' ? {} : load(name, ...rest));
const main = (f) => path.join(__dirname, '..', '..', 'src', 'main', f);
const fs = require('fs');
const os = require('os');

// Functions the modules keep to themselves are read from their source.
const priv = (file, names) => {
  const m = new Module(main(file), module);
  m.filename = main(file);
  m.paths = module.paths;
  m._compile(fs.readFileSync(main(file), 'utf8') + `\nmodule.exports.priv = { ${names.join(', ')} };`, main(file));
  return m.exports.priv;
};
const { parseTitle, workspaceFolder } = require(main('spaces.js'));
const { parseLink } = require(main('links.js'));
const { dropText } = require(main('drop.js'));
const { forwardsToVSCode } = require(main('shortcuts.js'));
const { SCRIPT } = require(main('code-command.js'));
const { Attention } = require(main('attention.js'));
const M = priv('machines.js', ['codeInstallHint', 'sshHost', 'remoteScript', 'Machine', 'DOWNLOAD_CLI_SCRIPT']);
const K = priv('herdr-keys.js', ['readKeys', 'controlByte']);

const cases = [];
const add = (name, args, expected) => cases.push({ name, args, expected: expected === undefined ? null : expected });
const attempt = (f, fallback = null) => { try { return f(); } catch { return fallback; } };

// A small repeatable random generator, so a failure can be run again.
let seed = Number(process.env.SEED || 1);
const rnd = (n) => ((seed = (seed * 1103515245 + 12345) % 2147483648), Math.floor((seed / 2147483648) * n));
const pick = (a) => a[rnd(a.length)];
const mix = (parts, max) => Array.from({ length: rnd(max) + 1 }, () => pick(parts)).join('');

const titles = ['host: label', 'a.b: x: y', 'host:label', ': x', 'h: ', 'h:', 'x', '', 'a b: c', 'h:: x', 'é: ü', 'h:\u00a0x', 'h: a\nb', 'h: a\u2028b'];
for (let i = 0; i < 400; i++) titles.push(mix(['a', ':', ' ', 'é', '.', '\u00a0', '\t', ': '], 7));
for (const t of titles) add('parseTitle', [t], parseTitle(t));

const hosts = ['mac', 'Mac.local', 'mac.lan', 'srv', 'srv.example.com', 'x.srv', ''];
for (const a of hosts) for (const b of hosts) {
  add('matchesHost', [[a], b], M.Machine.prototype.matchesHost.call({ hostnames: [a.toLowerCase()] }, b));
}
for (const t of ['host', 'me@host', 'ssh://me@host:22', 'ssh://host/x', 'a@b@c', 'host:22']) add('sshHost', [t], M.sshHost(t));
for (const l of ['my box', 'a//b', 'x_y.z-1', 'é!', '']) add('machineId', [l], l.replace(/[^\w.-]+/g, '-'));
for (const f of ['/home/me/a b', '/x/é&=+%*~!', '/a(b)\'"', '/']) {
  add('vscodeUrl', [47801, f, 'abc123'], M.Machine.prototype.vscodeUrl.call({ token: 'abc123', vscodePort: 47801 }, f));
}

const linkFix = (l) => l && { url: l.url ?? null, file: l.file ?? null, line: l.line ?? null, column: l.column ?? null };
const links = ['https://x.y/z', 'http://', 'https://a b', 'src/app.js:42:7', 'app.js', 'app', 'word:12', 'a.js:1:2:3', '~/x.txt', '/abs/f:3', '../up/x.js', './a/../b.c', 'a.', '.x', ':5', 'x/', 'a/b/../../..', 'é/ü.rs:9', 'a.js:', 'x.js:0', '~', '~/'];
for (let i = 0; i < 1500; i++) links.push(mix(['a', '/', '.', ':', '1', '23', '..', '~', '~/', 'b.js', ' ', 'http://', 'é'], 8));
for (const t of links) for (const [cwd, home] of [['/home/me/proj', '/home/me'], [null, null], ['/', '/root'], ['/a/../b/', null]]) {
  add('parseLink', [t, cwd, home], attempt(() => linkFix(parseLink(t, { cwd, home }))));
}

// Links on screen: the renderer's functions, on a made-up screen.
const renderer = fs.readFileSync(path.join(__dirname, '..', '..', 'src', 'renderer', 'terminal.js'), 'utf8');
const { linkAt } = new Function('term', renderer.slice(renderer.indexOf('const LINK_CHAR'), renderer.indexOf('const linkModifier')) + '\nreturn { linkAt };')(
  {
    get cols() { return screen[0].length; },
    get rows() { return screen.length; },
    element: { querySelector: () => ({ getBoundingClientRect: () => ({ left: 0, top: 0, width: screen[0].length, height: screen.length }) }) },
    buffer: { active: { viewportY: 0, getNullCell: () => ({ getChars() { return this.c; } }), getLine: (y) => screen[y] && { getCell: (x, cell) => ((cell.c = screen[y][x]), cell) } } },
  },
);
let screen;
for (let i = 0; i < 1500; i++) {
  const width = 8 + rnd(16);
  screen = Array.from({ length: 1 + rnd(5) }, () => {
    let line = mix(['src/a', 'b.js', ':12', ' ', '  ', 'https://x.y/', '.', 'word', '\u2502', 'é', '~/', ',', '(', 'aaaaaaaa'], 9).slice(0, width).padEnd(width, pick([' ', 'x', '/']));
    if (i % 3) line = line.slice(0, 4) + '\u2502' + line.slice(5);
    return [...line].map((c) => (rnd(40) ? c : ''));
  });
  const [x, y] = [rnd(width), rnd(screen.length)];
  add('linkAt', [screen.map((l) => l.map((c) => c.codePointAt(0) ?? 0)), x, y], linkAt(x + 0.5, y + 0.5) || null);
}

const uris = ['vscode-remote://127.0.0.1:47801/home/me/proj/app.py', 'file:///home/me/proj/a%20b.txt', 'file:///x/%zz', 'vscode-remote://h/home/me/proj/../q/./r', 'nonsense', 'file:///home/me/proj', 'vscode-remote://h/a/%2e%2e/b', 'file:///it\'s?q#f', 'vscode-remote://h/home/me/proj/%C3%A9'];
const drops = [];
for (const u of uris) drops.push([JSON.stringify([u]), '', []], [JSON.stringify([uris[0], u]), '/fallback/x', []]);
drops.push(['', '/a/b\r\n~/c d\nlabel\n  /home/me/proj/z  ', []], ['{', '', ['/tmp/a b', '/home/me/proj/in']], ['', '', []], ['[]', '~', []], ['[1]', '/y', []], ['', '', ['/home/me/proj', '/home/me/projx', '/home/me/proj/a/../../b', '/q\'q']]);
for (const [resources, text, files] of drops) for (const [cwd, home] of [['/home/me/proj', '/home/me'], [null, null], ['/', '/root'], ['/home/me/proj/', '/home/me']]) {
  add('dropText', [resources, text, files, cwd, home], dropText({ resources, text, files }, { cwd, home }));
}

const tmp = path.join(fs.mkdtempSync(path.join(os.tmpdir(), 'core-compare-')), 'config.toml');
for (const c of ['', '[keys]\nprefix = "ctrl+a"', '[keys]\nprefix = ["ctrl+x", "f1"]\ncopy_mode = "prefix+v"', '[ui]\nprefix = "ctrl+q"', '[keys]\nprefix = "alt+a"', '[keys]\ncopy_mode = "ctrl+f"', '[ keys ]\n  prefix="CTRL+Z" # x', '[keys]\nprefix = ""', '[keys]\ncopy_mode = "prefix+é"', '[keys]\n[other]\nprefix = "ctrl+q"', '[[keys]]\nprefix = "ctrl+q"', '[keys]\nprefix_x = "ctrl+q"', '[keys]\ncopy_mode = "prefix+ab"']) {
  fs.writeFileSync(tmp, c);
  const keys = K.readKeys(tmp);
  const prefix = K.controlByte(keys.prefix);
  const m = keys.copy_mode.match(/^prefix\+(.)$/u);
  add('findSequence', [c], prefix && m ? prefix + m[1] + '?' : null);
}

const codes = ['KeyP', 'KeyE', 'KeyC', 'KeyV', 'KeyB', 'KeyJ', 'KeyK', 'KeyF', 'KeyQ', 'KeyZ', 'Digit1', 'Digit8', 'Digit9', 'Digit0', 'F1', 'F5', 'F6', 'F10', 'F11', 'F12', 'Tab', 'PageUp', 'PageDown', 'ArrowLeft', 'ArrowRight', 'ArrowUp', 'Backspace', 'Equal', 'Minus', 'Backquote', 'BracketLeft', 'Slash', 'Enter', 'Space', 'MetaLeft', 'ControlLeft', 'ShiftLeft', 'AltRight', 'NumpadAdd'];
for (const code of codes) for (let m = 0; m < 16; m++) for (const platform of ['darwin', 'linux']) {
  const input = { type: 'keyDown', code, control: !!(m & 1), alt: !!(m & 2), shift: !!(m & 4), meta: !!(m & 8) };
  add('forwards', [code, input.control, input.alt, input.shift, input.meta, platform], forwardsToVSCode(input, platform));
}

for (const [code, payload] of [[9, 'Claude: done: now'], [9, 'plain'], [9, ': x'], [9, ''], [777, 'notify;T;B'], [777, 'notify;T'], [777, 'notify'], [777, 'other;T;B'], [777, 'notify;T;B;C']]) {
  let got = null;
  Attention.prototype.onOsc.call({ notify: (_e, title, body) => { got = { title: title ?? '', body }; } }, code, payload);
  add('osc', [code, payload], got);
}

for (const system of ['Darwin', 'Linux', '']) for (const distro of ['ubuntu debian', 'Debian ', 'arch', 'fedora', 'rhel centos', 'nixos', '']) for (const snap of [true, false]) for (const arch of ['x86_64', 'aarch64', 'armv7l', 'riscv64']) {
  add('codeInstallHint', [system, distro, snap, arch], M.codeInstallHint({ system, distro, snap, arch }));
}

const b64 = (t) => Buffer.from(t).toString('base64');
for (const pane of [null, {}, { tokens: {} }, { tokens: { spaceherd_id: '1', spaceherd_0: b64('f:/a/b:12') } }, { tokens: { spaceherd_id: '1', spaceherd_0: b64('d:/a é/' + 'x'.repeat(200)).slice(0, 80), spaceherd_1: b64('d:/a é/' + 'x'.repeat(200)).slice(80) } }, { tokens: { spaceherd_id: '1', spaceherd_0: b64('x:/a') } }, { tokens: { spaceherd_id: '1', spaceherd_0: b64('f:rel') } }, { tokens: { spaceherd_0: b64('f:/a') } }, { tokens: { spaceherd_id: '1', spaceherd_0: b64('f:/a\nb') } }, { tokens: { spaceherd_id: '1', spaceherd_1: b64('f:/a') } }]) {
  let got = null;
  const self = { id: 'm', herdr: { request: () => Promise.resolve() }, emit: (_e, _p, r) => { got = r; } };
  M.Machine.prototype.checkOpenRequest.call(self, pane);
  add('openRequest', [pane], got);
}

for (let i = 0; i < 300; i++) {
  const tabs = Array.from({ length: rnd(5) }, (_, t) => ({ tab_id: `t${t}`, workspace_id: `w${rnd(2)}`, number: rnd(4) }));
  const panes = Array.from({ length: rnd(8) }, (_, p) => ({ pane_id: `p${p}`, tab_id: `t${rnd(5)}`, cwd: pick([null, '', '/a', '/b', '/c']) }));
  add('workspaceFolder', [{ tabs, panes }, 'w0'], workspaceFolder({ tabs, panes }, 'w0'));
}

// config.js reads its folder and platform when loaded, so each case gets a copy.
for (const platform of ['darwin', 'linux']) for (const user of [null, '{}', 'broken', '{"machines":[],"terminal":{"fontSize":20},"extra":{"a":[1,2.5]}}', '{"vscodeUserSettings":{"window.menuBarVisibility":null,"x":1},"herdr":null,"notifications":{"system":"always"},"maxLiveViews":2}']) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'core-compare-'));
  if (user !== null) fs.writeFileSync(path.join(dir, 'config.json'), user);
  const real = [process.platform, os.hostname];
  process.env.SPACEHERD_DIR = dir;
  Object.defineProperty(process, 'platform', { value: platform });
  os.hostname = () => 'Test.local';
  delete require.cache[main('config.js')];
  add('config', [user, 'Test.local', platform], require(main('config.js')).loadConfig());
  Object.defineProperty(process, 'platform', { value: real[0] });
  os.hostname = real[1];
}

for (const v of [{}, [], { a: {}, b: [], c: [1, { d: null }], e: 'é"\\\n\u2028', f: 0.42, h: -0.5, i: 123456789012, j: true, k: 0.1 + 0.2, m: '\u007f\u0001' }]) add('pretty', [v], JSON.stringify(v, null, 2));
add('remote', [47800, 'code'], M.remoteScript({ remotePort: 47800, codeCommand: 'code' }));
add('scripts', [], [SCRIPT, M.DOWNLOAD_CLI_SCRIPT]);

const out = execFileSync(path.join(__dirname, '..', 'zig-out', 'bin', 'core-testcli'), {
  input: cases.map((c) => JSON.stringify([c.name, ...c.args]) + '\n').join(''),
  maxBuffer: 1 << 28,
  encoding: 'utf8',
}).split('\n');
const counts = {};
let failed = 0;
cases.forEach((c, i) => {
  counts[c.name] = (counts[c.name] || 0) + 1;
  // Through JSON, so key order counts but undefined doesn't.
  const want = JSON.stringify(c.expected);
  const got = attempt(() => JSON.stringify(JSON.parse(out[i])), out[i]);
  if (want === got) return;
  if (++failed <= 15) console.log(`${c.name}(${JSON.stringify(c.args).slice(0, 200)})\n  JavaScript ${want.slice(0, 300)}\n  Zig        ${String(got).slice(0, 300)}`);
});
console.log(Object.entries(counts).map(([k, n]) => `${k} ${n}`).join(', '));
console.log(failed ? `${failed} of ${cases.length} differ` : `all ${cases.length} the same`);
process.exit(failed ? 1 : 0);
