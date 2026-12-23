// When another app offers text only as UTF8_STRING or text/plain;charset=utf-8,
// WebKitGTK fires paste with the text but empty types and items, and VS Code
// ignores it. Send the same paste again with the type filled in.
window.addEventListener('paste', (e) => {
  const text = e.isTrusted && !e.clipboardData.types.length && e.clipboardData.getData('text/plain');
  if (!text) return;
  e.preventDefault();
  e.stopImmediatePropagation();
  const clipboardData = new DataTransfer();
  clipboardData.setData('text/plain', text);
  const again = new ClipboardEvent('paste', { clipboardData, bubbles: true, cancelable: true, composed: true });
  if (e.target.dispatchEvent(again)) document.execCommand('insertText', false, text);
}, true);
