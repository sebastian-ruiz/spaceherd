# VS Code's side: opening, settings, links, focus, the divider and drags.
import sys; sys.dont_write_bytecode = True
from fixture import *
from vscode import *

app = App(63, {'vscodeUserSettings': {'editor.fontSize': 17}})
try:
    check('starts', app.start())
    app.run('cd ~/proj && clear')
    app.wait(lambda: app.state()['title'].endswith(' — local'))
    app.run('echo open src/app.py:42 now')
    app.wait(lambda: app.find('open src'))
    time.sleep(2) # the core asks herdr for the pane's folder every 1.5 s

    app.call('menu', name='toggle-vscode')
    check('the menu turns VS Code on', app.wait(lambda: app.state()['open'], 3))
    check('VS Code loads', app.wait(lambda: app.state()['active'] and app.js(READY) is True, 30), app.state())
    check('at the pane\'s folder', 'home%2Fproj' in app.state()['active'], app.state()['active'])
    settings = "const db = await new Promise(r => { const q = indexedDB.open('vscode-web-db'); q.onsuccess = () => r(q.result) }); const v = await new Promise(r => { const q = db.transaction('vscode-userdata-store').objectStore('vscode-userdata-store').get('/User/settings.json'); q.onsuccess = () => r(q.result) }); db.close(); return v ? new TextDecoder().decode(v) : ''"
    check('user settings are written', app.wait(lambda: '"editor.fontSize": 17' in str(app.js(settings)), 10), app.js(settings))
    check('and the config\'s defaults', '"window.menuBarVisibility": "classic"' in str(app.js(settings)))
    check('VS Code sees a dark system, as herdr is dark', app.js("return matchMedia('(prefers-color-scheme: dark)').matches") is True)
    check('the menu bar shows', app.wait(lambda: app.js("return !!document.querySelector('.menubar .menubar-menu-title') && !document.querySelector('.menubar.compact')") is True, 15))
    time.sleep(2)
    check('herdr kept the keyboard while it loaded', app.state()['focus'] == 'herdr', app.state()['focus'])

    # Ctrl+click on a path.
    x, y = app.find('src/app.py:42')
    app.click_cell(x + 3, y, mod='ctrl')
    check('Ctrl+click opens the file', app.wait(lambda: 'app.py' in str(app.js(TABS)), 15), app.js(TABS))
    check('at the line', app.wait(lambda: 'Ln 42' in str(app.js(CURSOR)), 5), app.js(CURSOR))
    check('and VS Code has the keyboard', app.wait(lambda: app.state()['focus'] == 'vscode', 3))
    size = app.js("return getComputedStyle(document.querySelector('.view-lines')).fontSize")
    check('with the configured font size', size == '17px', size)
    app.type('xy')
    check('typing goes to the editor', app.wait(lambda: 'xyline_42' in str(app.js(EDITOR)), 3), str(app.js(EDITOR))[-300:])
    app.key('ctrl+z')
    check('Ctrl+Z undoes', app.wait(lambda: 'xyline_42' not in str(app.js(EDITOR)), 3))
    app.copied('pasted')
    app.key('ctrl+v')
    check('Ctrl+V pastes what another app copied', app.wait(lambda: 'pastedline_42' in str(app.js(EDITOR)), 3), str(app.js(EDITOR))[-300:])
    app.key('ctrl+z')
    app.key('Home', 'shift+End', 'ctrl+c')
    check('Ctrl+C copies for other apps', app.wait(lambda: 'line_42 = 42' in app.copied(), 5), app.copied())

    # Focus and shortcuts.
    app.key('ctrl+super+Left')
    check('Ctrl+Super+Left focuses herdr', app.wait(lambda: app.state()['focus'] == 'herdr', 3))
    app.key('ctrl+shift+p')
    check('Ctrl+Shift+P from herdr opens the command palette', app.wait(lambda: app.js(QUICK) is True, 3), app.state()['focus'])
    check('with the keyboard in VS Code', app.wait(lambda: app.state()['focus'] == 'vscode', 3))
    app.key('Escape')
    app.key('ctrl+super+Left')
    app.key('ctrl+super+Right')
    check('Ctrl+Super+Right focuses VS Code', app.wait(lambda: app.state()['focus'] == 'vscode', 3))
    app.click_cell(4, 8)
    check('a click focuses herdr', app.wait(lambda: app.state()['focus'] == 'herdr', 3))
    app.click(1100, 500)
    check('a click focuses VS Code', app.wait(lambda: app.state()['focus'] == 'vscode', 3))

    # The divider.
    x, y = map(round, app.state()['divider'])
    app.drag(x, y, 700, y)
    check('the divider moves', app.wait(lambda: abs(app.state()['ratio'] - 0.5) < 0.02, 2), (x, app.state()['ratio']))
    time.sleep(0.5)
    saved = lambda: json.load(open(app.path('home/.config/spaceherd/state.json')))
    check('and is remembered', abs(saved()['terminalWidth'] - 0.5) < 0.02, saved())

    # The file manager, links and drags.
    app.call('log')
    app.js(f"window.open('spaceherd://reveal?path=' + encodeURIComponent('{app.path('home/proj/README.md')}'))")
    app.js("window.open('https://example.com/x')")
    log = []
    app.wait(lambda: log.extend(app.call('log')) or len(log) >= 2, 3)
    check('Reveal in the file manager', f'reveal {app.path("home/proj/README.md")}' in log, log)
    check('links open in the browser', 'open https://example.com/x' in log, log)
    row = "[...document.querySelectorAll('.explorer-folders-view .monaco-list-row')].find(r => r.textContent.includes('README.md'))"
    app.wait(lambda: app.js(f'return !!{row}') is True, 10)
    r = app.js(f'const b = {row}.getBoundingClientRect(); return [b.left + 60, b.top + b.height / 2]')
    vx, vy = app.state()['page']
    app.drag(round(vx + r[0]), round(vy + r[1]), 200, 400)
    check('a drag from the Explorer drops a relative path on herdr', app.wait(lambda: '> README.md' in app.call('text'), 3), (app.state()['dragged'], app.call('text')[:600]))
    # Weston takes the keyboard for the drag and gives it back with a click.
    app.click_cell(4, 8)
    app.key('ctrl+u')

    # `spaceherd open` in a pane, and a preview, which is a webview.
    app.run('~/.config/spaceherd/bin/spaceherd open README.md')
    check('spaceherd open opens a file', app.wait(lambda: 'README.md' in str(app.js(TABS)), 15), app.js(TABS))
    time.sleep(0.5)
    app.key('ctrl+shift+v')
    check('Markdown preview opens', app.wait(lambda: 'Markdown Preview' in str(app.js('return document.body.innerText')), 8), app.js(TABS))
    time.sleep(1.5)
    check('and the page lives on', app.js(READY) is True and 'page ended' not in open(app.path('app.log')).read())
    app.snap(f'/tmp/preview-{"wayland" if WAYLAND else "x11"}.png')
    check('quits cleanly', app.stop() == 0)
finally:
    app.cleanup()
finish()
