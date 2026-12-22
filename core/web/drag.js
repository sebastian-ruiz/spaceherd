// Notes the files VS Code puts in a drag ("ResourceURLs", see
// fillEditorsDragData in src/vs/workbench/browser/dnd.ts), for a drop on herdr:
// outside the page, browsers hide types they don't know.
{
  const { setData } = DataTransfer.prototype;
  const post = (value) => window.webkit?.messageHandlers.spaceherd?.postMessage(value);
  window.addEventListener('dragstart', () => post(''), true);
  DataTransfer.prototype.setData = function (type, data) {
    if (String(type).toLowerCase() === 'resourceurls') post(String(data));
    return setData.call(this, type, data);
  };
}
