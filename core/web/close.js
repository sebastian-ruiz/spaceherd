// Before leaving VS Code's page: lets it save the open editors and layout.
// When a page is about to unload, VS Code starts saving and, if nothing
// objects, closes its storage at once, which drops what it was saving. By
// default it objects while a modifier key is down (window.confirmBeforeClose),
// so press one the first time, and ask again once the saving is done.
// Resolves with false when it keeps objecting: it has unsaved changes that it
// can't back up.
async function prepareToClose() {
  const leave = () => !window.dispatchEvent(new Event('beforeunload', { cancelable: true }));
  const key = (type, metaKey) => window.dispatchEvent(new KeyboardEvent(type, { key: 'Meta', code: 'MetaLeft', keyCode: 91, metaKey, bubbles: true }));
  key('keydown', true);
  let objects = leave();
  key('keyup', false);
  // Usually done at once, but a slow computer can need seconds.
  for (const end = Date.now() + 6000; objects && Date.now() < end; ) {
    await new Promise((r) => setTimeout(r, 100));
    objects = leave();
  }
  return !objects;
}
