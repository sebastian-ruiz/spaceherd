// Opens a file in VS Code from outside it, as typing Cmd+P, the path and Enter
// would: VS Code in a browser takes no commands from the page's host. Runs in
// VS Code's page. `target` is "/abs/file.js:42:7".
async function quickOpen(target) {
  const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
  const until = async (test, ms, step = 50) => {
    for (const end = Date.now() + ms; Date.now() < end; await sleep(step)) if (test()) return true;
    return false;
  };
  const press = (key, code, keyCode, mods) => {
    const event = { key, code, keyCode, which: keyCode, bubbles: true, cancelable: true, composed: true, ...mods };
    for (const type of ['keydown', 'keyup']) (document.activeElement || document.body).dispatchEvent(new KeyboardEvent(type, event));
  };
  const input = () => document.querySelector('.quick-input-widget .quick-input-box input');
  const isOpen = () => !!input() && document.activeElement === input();
  const mac = navigator.platform.startsWith('Mac');

  if (!(await until(() => document.querySelector('.monaco-workbench .part.editor'), 30000, 250))) return false;
  // Right after the workbench appears it may not handle keys yet. If Quick Open
  // never comes up nothing is typed: it would land in an editor.
  let open = false;
  for (let attempt = 0; attempt < 20 && !open; attempt++) {
    press('p', 'KeyP', 80, mac ? { metaKey: true } : { ctrlKey: true });
    open = await until(isOpen, 500);
  }
  if (!open) return false;
  input().select();
  document.execCommand('insertText', false, target);
  // Enter picks the first result, so wait until that is the file: before its
  // search finishes, Quick Open lists recently opened editors. If the file
  // never shows up, leave Quick Open open rather than pick another. The search
  // takes several seconds on a slow computer where VS Code is still starting.
  const name = target.replace(/(:\d+){1,2}$/, '').split('/').pop();
  const found = () => document.querySelector('.quick-input-widget .quick-input-list .monaco-list-row')?.textContent.includes(name);
  const waiting = () => isOpen() && input().value === target;
  await until(() => !waiting() || found(), 30000, 100);
  if (!waiting() || !found()) return false;
  press('Enter', 'Enter', 13);
  return true;
}
