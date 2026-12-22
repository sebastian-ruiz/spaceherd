// Plays random sessions (titles, snapshots, focus changes, menu clicks, slow
// servers) through the Electron app's Spaces and Attention and through the Zig
// core, and compares what each tells the app to do:
//   zig build testcli && node test/sessions.js [COUNT]
const { execFileSync } = require('child_process');
const { EventEmitter } = require('events');
const fs = require('fs');
const os = require('os');
const path = require('path');
const Module = require('module');
const main = (f) => path.join(__dirname, '..', '..', 'src', 'main', f);

let events, appFocused, badge;
const electron = {
  app: { dock: { setBadge: (b) => { const n = Number(b || 0); if (n !== badge) { badge = n; events.push({ event: 'badge', count: n }); } }, bounce: () => events.push({ event: 'bounce' }) } },
  BrowserWindow: { getFocusedWindow: () => (appFocused ? {} : null) },
  Notification: class { constructor(o) { this.o = o; } on(_n, f) { this.f = f; } show() { events.push({ event: 'notify', title: this.o.title, body: this.o.body }); } },
};
const load = Module._load;
Module._load = (name, ...rest) => (name === 'electron' ? electron : load(name, ...rest));
const { Spaces } = require(main('spaces.js'));
const { Attention } = require(main('attention.js'));

// A clock the test moves. Promise callbacks run between steps.
let now, timers;
const realNow = Date.now;
const realTimeout = setTimeout;
const flush = () => new Promise((r) => setImmediate(r));

let seed = Number(process.env.SEED || 1);
const rnd = (n) => ((seed = (seed * 1103515245 + 12345) % 2147483648), Math.floor((seed / 2147483648) * n));
const pick = (a) => a[rnd(a.length)];

function makeSnapshot() {
  const workspaces = Array.from({ length: rnd(3) + 1 }, (_, i) => ({ workspace_id: `w${i}`, label: pick(['one', 'two', 'é x']) }));
  const tabs = workspaces.flatMap((w, i) => Array.from({ length: rnd(3) }, (_, t) => ({ tab_id: `${i}t${t}`, workspace_id: w.workspace_id, number: rnd(3) })));
  const panes = tabs.flatMap((t) => Array.from({ length: rnd(2) + 1 }, (_, p) => ({ pane_id: `${t.tab_id}p${p}`, tab_id: t.tab_id, workspace_id: t.workspace_id, cwd: pick(['/a', '/b c', '', null]), foreground_cwd: pick(['/fg', null]), agent_status: pick(['idle', 'working', 'blocked', 'done', 'unknown']), agent: pick(['claude', null]) })));
  return {
    workspaces, tabs, panes,
    agents: panes.filter(() => rnd(2)).map((p) => ({ pane_id: p.pane_id, name: pick(['fixer', null]) })),
    focused_workspace_id: pick([...workspaces.map((w) => w.workspace_id), 'gone', null]),
    focused_pane_id: panes.length ? pick(panes).pane_id : null,
  };
}

function makeSession() {
  const config = {
    folderOverrides: rnd(3) ? {} : { 'm0:two': '/over' },
    notifications: { system: pick(['always', 'unfocused', 'never']), events: pick([['blocked', 'done', 'herdr'], ['blocked'], []]), bounce: !rnd(3) },
    machines: [{ id: 'm0', type: 'local', hostnames: ['mac'], vscodePort: 47800 }, { id: 'm1', type: 'ssh', ssh: 'x', hostnames: ['srv.lan'], vscodePort: 47801 }],
  };
  const steps = [];
  for (let i = 0; i < 30; i++) {
    const m = rnd(2);
    const last = steps.findLast((s) => s[0] === 'snapshot');
    steps.push(pick([
      () => ['title', pick(['mac: one', 'srv: two', 'mac: two', 'late.host: x', 'herdr', ''])],
      () => ['snapshot', m, makeSnapshot()],
      () => ['snapshot', m, last && rnd(2) ? { ...last[2], focused_workspace_id: pick(['w0', 'w1']) } : makeSnapshot()],
      () => ['focused', m, pick(['w0', 'w1', 'w2', 'gone'])],
      () => ['wait', pick([10, 400, 990, 2500])],
      () => ['wait', 1000],
      () => ['toggle'],
      () => ['toggle'],
      () => ['repin'],
      () => ['ready', m],
      () => ['status', m, pick(['connecting', 'waiting'])],
      () => ['hostname', 1, pick(['late.host', 'srv.lan'])],
      () => ['app_focus', !!rnd(2)],
    ])());
  }
  return { config, steps };
}

async function runJs({ config, steps }) {
  events = [];
  appFocused = true;
  badge = 0;
  now = 1000;
  timers = [];
  Date.now = () => now;
  global.setTimeout = (f, ms) => { const t = { at: now + ms, f }; timers.push(t); return t; };
  global.clearTimeout = (t) => { timers = timers.filter((x) => x !== t); };
  const data = { pinnedFolders: {} };
  const state = {
    get: (k, d) => data[k] ?? d,
    set: (k, v) => { data[k] = v; },
    getPinned: (k) => data.pinnedFolders[k],
    setPinned: (k, f) => { data.pinnedFolders[k] = f; },
  };
  const machines = config.machines.map((def) => {
    const m = new EventEmitter();
    Object.assign(m, { id: def.id, hostnames: [...def.hostnames], snapshot: null, lastFocusAt: 0 });
    m.vscodeReady = new Promise((r) => { m.resolve = r; });
    m.matchesHost = (h) => m.hostnames.some((n) => n === h.toLowerCase() || n.split('.')[0] === h.toLowerCase().split('.')[0]);
    m.vscodeUrl = (folder) => `http://127.0.0.1:${def.vscodePort}/?${new URLSearchParams({ folder, tkn: 'tok' })}`;
    return m;
  });
  const views = {
    views: new Map(),
    hide: () => events.push({ event: 'hide' }),
    showMessage: (text, detail) => events.push({ event: 'message', text, ...(detail ? { detail } : {}) }),
    show(key, { url, partition }) { this.views.set(key, 1); events.push({ event: 'show', key, machine: partition.replace('persist:vscode-', ''), url }); },
    close(key) { this.views.delete(key); events.push({ event: 'close', key }); },
  };
  const spaces = new Spaces({ machines, views, config, state });
  spaces.on('layout', (open) => events.push({ event: 'layout', open }));
  // As in main.js.
  spaces.on('changed', (t) => events.push({ event: 'title', title: t ? `${t.workspace.label} — ${t.machine.id}` : 'spaceherd' }));
  new Attention({ machines, settings: config.notifications, onActivate() {} });
  const out = [];
  for (const [what, x, y] of steps) {
    const m = machines[x];
    if (what === 'title') spaces.onTitle(x);
    else if (what === 'snapshot') {
      // machines.js: refresh()
      const before = m.snapshot?.focused_workspace_id;
      m.snapshot = structuredClone(y);
      m.emit('snapshot', m.snapshot);
      if (before !== undefined && before !== y.focused_workspace_id) { m.lastFocusAt = now; m.emit('focus'); }
    } else if (what === 'focused') {
      m.lastFocusAt = now;
      if (m.snapshot) m.snapshot.focused_workspace_id = y;
      m.emit('focus');
    } else if (what === 'wait') {
      const end = now + x;
      for (;;) {
        const t = timers.filter((q) => q.at <= end).sort((a, b) => a.at - b.at)[0];
        if (!t) break;
        timers = timers.filter((q) => q !== t);
        now = t.at;
        t.f();
      }
      now = end;
    } else if (what === 'toggle') spaces.toggleVSCode();
    else if (what === 'repin') spaces.repinToFocusedPane();
    else if (what === 'ready') m.resolve();
    else if (what === 'status') { m.vscodeStatus = y; m.emit('vscode-status', y); }
    else if (what === 'hostname') { if (!m.hostnames.includes(y)) { m.hostnames.push(y); data.machineHostnames = { ...data.machineHostnames, [m.id]: [...(data.machineHostnames?.[m.id] || []), y] }; m.emit('hostname', y); } }
    else if (what === 'app_focus') appFocused = x;
    await flush();
    await flush();
    out.push(events);
    events = [];
  }
  Date.now = realNow;
  global.setTimeout = realTimeout;
  return { out, data };
}

// What the app sees at the end of a step. Repeated messages say the same
// thing, and only the last one stays on screen; the core also sends fewer.
function settle(list) {
  const screen = list.filter((e) => ['message', 'show', 'hide'].includes(e.event)).slice(-1);
  const rest = list.filter((e) => !['message', 'show', 'hide'].includes(e.event)).map(({ machine, workspace, ...e }) => e);
  return JSON.stringify([rest.sort((a, b) => a.event.localeCompare(b.event)), screen]);
}
const sorted = (o) => JSON.stringify(Object.fromEntries(Object.entries(o).filter(([, v]) => Object.keys(v).length).map(([k, v]) => [k, Object.fromEntries(Object.entries(v).sort())]).sort()));

(async () => {
  const count = Number(process.argv[2] || 2000);
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'core-sessions-'));
  const sessions = Array.from({ length: count }, makeSession);
  const lines = execFileSync(path.join(__dirname, '..', 'zig-out', 'bin', 'core-testcli'), {
    input: sessions.map((s, i) => JSON.stringify(['session', s.config, path.join(dir, `${i}.json`), s.steps]) + '\n').join(''),
    maxBuffer: 1 << 30, encoding: 'utf8', stdio: ['pipe', 'pipe', 'inherit'],
  }).split('\n');
  let failed = 0, seen = {};
  for (let i = 0; i < count; i++) {
    const js = await runJs(sessions[i]);
    const zig = JSON.parse(lines[i]);
    const state = zig.pop();
    const steps = [[]];
    for (const e of zig) if (e === '-') steps.push([]); else steps.at(-1).push(e);
    for (const e of js.out.flat()) seen[e.event] = (seen[e.event] || 0) + 1;
    // A screen that didn't change needn't be sent again.
    let screenJs = '', screenZig = '';
    const last = (l, before) => { const s = l.filter((e) => ['message', 'show', 'hide'].includes(e.event)).at(-1); return s ? JSON.stringify(s) : before; };
    let bad = -1;
    for (let k = 0; k < js.out.length && bad < 0; k++) {
      screenJs = last(js.out[k], screenJs);
      screenZig = last(steps[k], screenZig);
      const [a, b] = [JSON.parse(settle(js.out[k]))[0], JSON.parse(settle(steps[k]))[0]];
      if (JSON.stringify(a) !== JSON.stringify(b) || screenJs !== screenZig) bad = k;
    }
    if (bad < 0 && sorted(js.data) !== sorted(state)) bad = 'state';
    if (bad === -1) continue;
    if (++failed > 3) continue;
    console.log(`session ${i}, step ${bad}: ${JSON.stringify(sessions[i].steps[bad] ?? '').slice(0, 300)}\n  JavaScript ${bad === 'state' ? sorted(js.data) : JSON.stringify(js.out[bad]) + ' screen ' + screenJs}\n  Zig        ${bad === 'state' ? sorted(state) : JSON.stringify(steps[bad]) + ' screen ' + screenZig}`);
    console.log('  before:', sessions[i].steps.slice(Math.max(0, bad - 5), bad).map((s) => JSON.stringify(s).slice(0, 90)).join(' '));
  }
  fs.rmSync(dir, { recursive: true });
  console.log(JSON.stringify(seen));
  console.log(failed ? `${failed} of ${count} sessions differ` : `all ${count} sessions the same`);
  process.exit(failed ? 1 : 0);
})();
