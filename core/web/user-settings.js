// Applies `vscodeUserSettings` from the config to VS Code's user settings.
// Runs in VS Code's page: in a browser it keeps them in IndexedDB, not on disk,
// and application-scoped settings (window.menuBarVisibility, ...) are read only
// from there. The layout is VS Code's (src/vs/workbench/browser/web.main.ts and
// src/vs/platform/files/browser/indexedDBFileSystemProvider.ts).

// `text` (JSON with comments) with `settings` set at the top level, or null
// when nothing changes. The rest of the text stays as it is.
function mergeSettings(text, settings) {
  let out = text.trim() ? text : '{}\n';
  for (const [key, value] of Object.entries(settings)) {
    if (value === null) continue;
    const object = topLevel(out);
    if (!object) return null; // not an object: leave it to the user
    const entry = object.entries.findLast((e) => e.key === key);
    const json = JSON.stringify(value, null, 4).replace(/\n/g, '\n    ');
    if (entry) {
      if (JSON.stringify(entry.value) !== JSON.stringify(value)) out = out.slice(0, entry.start) + json + out.slice(entry.end);
      continue;
    }
    const line = `\n    ${JSON.stringify(key)}: ${json}`;
    const last = object.entries.at(-1);
    if (!last) out = `${out.slice(0, object.open)}${line}\n${out.slice(object.open)}`;
    else if (object.comma) out = out.slice(0, object.comma) + line + out.slice(object.comma);
    else out = `${out.slice(0, last.end)},${line}${out.slice(last.end)}`;
  }
  return out === text ? null : out;
}

// The object's properties and where their values are; `open` is just after the
// brace, `comma` just after a trailing comma.
function topLevel(text) {
  const tokens = [];
  for (const m of text.matchAll(/\s+|\/\/[^\n]*|\/\*[\s\S]*?(?:\*\/|$)|"(?:[^"\\\n]|\\.)*"|[{}[\],:]|[^\s{}[\],:"/]+|./gu)) {
    if (!/^(\s|\/[/*]|\ufeff)/.test(m[0])) tokens.push({ text: m[0], start: m.index, end: m.index + m[0].length });
  }
  if (tokens[0]?.text !== '{') return null;
  const entries = [];
  let comma = 0;
  let i = 1;
  while (tokens[i] && tokens[i].text !== '}') {
    if (tokens[i].text === ',') { comma = tokens[i++].end; continue; }
    if (tokens[i].text[0] !== '"' || tokens[i + 1]?.text !== ':') return null;
    const key = tokens[i];
    const first = (i += 2);
    let depth = 0;
    for (; tokens[i]; i++) {
      const t = tokens[i].text;
      if (depth === 0 && (t === ',' || t === '}')) break;
      if (t === '{' || t === '[') depth++;
      if (t === '}' || t === ']') depth--;
    }
    if (i === first || !tokens[i]) return null;
    const parts = tokens.slice(first, i).map((t) => t.text);
    const plain = parts.filter((t, n) => t !== ',' || !/^[}\]]$/.test(parts[n + 1])).join(' ');
    try {
      entries.push({ key: JSON.parse(key.text), value: JSON.parse(plain), start: tokens[first].start, end: tokens[i - 1].end });
    } catch {
      return null;
    }
    comma = 0;
  }
  return tokens[i] ? { entries, comma, open: tokens[0].end } : null;
}

// Writes the settings into VS Code's browser storage, on a page of its origin.
// With `create`, for before VS Code's own page loads: makes the storage as VS
// Code would. It throws away one that lacks a store it wants, so on a newer VS
// Code this may do nothing, and the call after loading does it.
// Without, waits for VS Code to make it, and resolves with true when VS Code
// should reload: a new file is missing from the workbench's cached file tree
// until then. An existing one updates live.
async function applySettings(settings, create) {
  const path = '/User/settings.json';
  const name = 'vscode-web-db';
  const store = 'vscode-userdata-store';
  const deadline = Date.now() + 15000;
  while (!create && !(await indexedDB.databases()).some((d) => d.name === name)) {
    if (Date.now() > deadline) return false;
    await new Promise((r) => setTimeout(r, 200));
  }
  const done = (request) => new Promise((resolve, reject) => {
    request.onsuccess = () => resolve(request.result);
    request.onerror = () => reject(request.error);
  });
  const request = indexedDB.open(name);
  if (create) request.onupgradeneeded = () => [store, 'vscode-logs-store', 'vscode-filehandles-store'].forEach((s) => request.result.createObjectStore(s));
  const db = await done(request);
  let text;
  try {
    const value = await done(db.transaction(store).objectStore(store).get(path));
    text = value === undefined ? '' : typeof value === 'string' ? value : new TextDecoder().decode(value);
    const merged = mergeSettings(text, settings);
    if (merged === null) return false;
    await done(db.transaction(store, 'readwrite').objectStore(store).put(new TextEncoder().encode(merged), path));
  } finally {
    db.close();
  }
  // As VS Code's own provider tells other windows (0 = updated).
  const channel = new BroadcastChannel('vscode.indexedDB.vscode-userdata.changes');
  channel.postMessage([{ type: 0, resource: { scheme: 'vscode-userdata', authority: '', path, query: '', fragment: '' } }]);
  channel.close();
  return text === '';
}
