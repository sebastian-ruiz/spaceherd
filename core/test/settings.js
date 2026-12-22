// Checks core/web/user-settings.js against jsonc-parser, which the Electron app
// uses for the same.
const fs = require('fs');
const path = require('path');
const jsonc = require('jsonc-parser');
const { merged } = (() => {
  const Module = require('module');
  const load = Module._load;
  Module._load = (name, ...rest) => (name === 'electron' ? {} : load(name, ...rest));
  return require(path.join(__dirname, '..', '..', 'src', 'main', 'vscode-settings.js'));
})();
const mergeSettings = new Function(fs.readFileSync(path.join(__dirname, '..', 'web', 'user-settings.js'), 'utf8') + '\nreturn mergeSettings;')();

let seed = Number(process.env.SEED || 1);
const rnd = (n) => ((seed = (seed * 1103515245 + 12345) % 2147483648), Math.floor((seed / 2147483648) * n));
const pick = (a) => a[rnd(a.length)];
const space = () => pick(['', '', ' ', '\n', '\n    ', '\t', ' // it\'s "x": 1, {\n', '/* a, } */', '\r\n']);
const keys = ['a', 'b.c', 'd"q', 'é', 'editor.fontSize', '[markdown]'];
const value = (depth) => {
  const k = rnd(depth ? 7 : 5);
  if (k < 5) return pick(['1', '-0.5', 'true', 'null', '"x // y"', '"a\\"}"', '"é"', '""']);
  const items = Array.from({ length: rnd(3) }, () => (k === 5 ? value(depth - 1) : `${JSON.stringify(pick(keys))}${space()}:${space()}${value(depth - 1)}`));
  const body = items.map((i) => space() + i + space()).join(',') + (items.length && !rnd(3) ? ',' : '') + space();
  return k === 5 ? `[${body}]` : `{${body}}`;
};
const comments = (t) => {
  const found = [];
  jsonc.visit(t, { onComment: (offset, length) => found.push(t.slice(offset, offset + length)) }, {});
  return found.join('|');
};
let failed = 0;
const total = 5000;
for (let i = 0; i < total; i++) {
  const used = keys.filter(() => rnd(2));
  const props = used.map((k) => `${space()}${JSON.stringify(k)}${space()}:${space()}${value(2)}${space()}`);
  const text = rnd(20) ? `${space()}{${props.join(',')}${props.length && !rnd(3) ? ',' : ''}${space()}}${space()}` : pick(['', ' \n']);
  const settings = Object.fromEntries(keys.filter(() => rnd(2)).map((k) => [k, pick([1, 'x', true, null, { a: [1, 'b'] }, [], '//'])]));
  const want = merged(text, settings);
  const got = mergeSettings(text, settings);
  const errors = [];
  const same = (want === null) === (got === null) &&
    (want === null || JSON.stringify(Object.entries(jsonc.parse(want)).sort()) === JSON.stringify(Object.entries(jsonc.parse(got, errors, { allowTrailingComma: true })).sort()) && !errors.length && comments(want) === comments(got));
  if (!same && ++failed <= 5) console.log(JSON.stringify({ text, settings, want, got }, null, 1));
}
for (const broken of ['[1]', 'x', '{', '{"a" 1}', '{"a":}']) if (mergeSettings(broken, { a: 2 }) !== null) { failed++; console.log('changed', broken); }
console.log(failed ? `settings: ${failed} of ${total} differ` : `settings: all ${total} the same`);
process.exit(failed ? 1 : 0);
