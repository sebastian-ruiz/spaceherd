# What the tests ask VS Code's page.
READY = "return !!document.querySelector('.monaco-workbench .part.editor') && document.readyState === 'complete'"
EDITOR = "return [...document.querySelectorAll('.editor-group-container.active .view-line')].map(l => l.textContent.replaceAll('\\u00a0', ' ')).join('\\n')"
TABS = "return [...document.querySelectorAll('.tab')].map(t => t.textContent).join('|')"
CURSOR = "return document.querySelector('[id=\"status.editor.selection\"]')?.textContent || ''"
QUICK = "return !!document.querySelector('.quick-input-widget')?.offsetHeight"
