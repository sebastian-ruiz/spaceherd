# VS Code's side: opening, settings, links, focus, switching and closing.
import sys; sys.dont_write_bytecode = True
from fixture import *

app = App({'vscodeUserSettings': {'editor.fontSize': 17}, 'maxLiveViews': 2})
READY = "return !!document.querySelector('.monaco-workbench .part.editor') && document.readyState === 'complete'"
EDITOR = "return [...document.querySelectorAll('.editor-group-container.active .view-line')].map(l => l.textContent.replaceAll('\\u00a0', ' ')).join('\\n')"
TABS = "return [...document.querySelectorAll('.tab')].map(t => t.textContent).join('|')"
CURSOR = "return document.querySelector('[id=\"status.editor.selection\"]')?.textContent || ''"
QUICK = "return !!document.querySelector('.quick-input-widget')?.offsetHeight"
try:
    check('starts', app.start())
    app.run('cd ~/proj && clear')
    app.wait(lambda: app.state()['title'].endswith(' — local'))
    app.run('echo open src/app.py:42 now')
    app.wait(lambda: app.find('open src'))
    time.sleep(2) # the core asks herdr for the pane's folder every 1.5 s

    app.call('menu', title='VS Code for This Space')
    check('the menu turns VS Code on', app.wait(lambda: app.state()['open'], 3))
    check('VS Code loads', app.wait(lambda: app.state()['active'] and app.js(READY) is True, 40), app.state())
    check('at the pane\'s folder', 'home%2Fproj' in app.state()['active'], app.state()['active'])
    settings = "const db = await new Promise(r => { const q = indexedDB.open('vscode-web-db'); q.onsuccess = () => r(q.result) }); const v = await new Promise(r => { const q = db.transaction('vscode-userdata-store').objectStore('vscode-userdata-store').get('/User/settings.json'); q.onsuccess = () => r(q.result) }); db.close(); return v ? new TextDecoder().decode(v) : ''"
    check('user settings are written', app.wait(lambda: '"editor.fontSize": 17' in str(app.js(settings)), 10), app.js(settings))
    check('and the config\'s defaults', '"window.menuBarVisibility": "classic"' in str(app.js(settings)))
    check('VS Code sees a dark system, as herdr is dark', app.js("return matchMedia('(prefers-color-scheme: dark)').matches") is True)
    check('the menu bar shows', app.wait(lambda: app.js("return !!document.querySelector('.menubar .menubar-menu-title') && !document.querySelector('.menubar.compact')") is True, 15))
    time.sleep(2)
    check('herdr kept the keyboard while it loaded', app.state()['focus'] == 'herdr', app.state()['focus'])

    # Cmd+click on a path.
    x, y = app.find('src/app.py:42')
    app.call('mouse', mods=['cmd'], **{'from': [x + 3, y]})
    check('Cmd+click opens the file', app.wait(lambda: 'app.py' in str(app.js(TABS)), 15), app.js(TABS))
    check('at the line', app.wait(lambda: 'Ln 42' in str(app.js(CURSOR)), 5), app.js(CURSOR))
    check('and VS Code has the keyboard', app.state()['focus'] == 'vscode')
    size = app.js("return getComputedStyle(document.querySelector('.view-lines')).fontSize")
    check('with the configured font size', size == '17px', size)
    app.key('x'); app.key('y')
    check('typing goes to the editor', app.wait(lambda: 'xyline_42' in str(app.js(EDITOR)), 3), str(app.js(EDITOR))[-300:])
    app.key('z', 'cmd')
    check('Cmd+Z undoes', app.wait(lambda: 'xyline_42' not in str(app.js(EDITOR)), 3))

    # Focus and shortcuts.
    app.key('left', 'ctrl', 'cmd')
    check('Ctrl+Cmd+Left focuses herdr', app.state()['focus'] == 'herdr')
    app.key('p', 'cmd')
    check('Cmd+P from herdr opens Quick Open', app.wait(lambda: app.js(QUICK) is True, 3))
    check('with the keyboard in VS Code', app.state()['focus'] == 'vscode')
    app.key('escape')
    app.key('left', 'ctrl', 'cmd')
    app.key('right', 'ctrl', 'cmd')
    check('Ctrl+Cmd+Right focuses VS Code', app.state()['focus'] == 'vscode')
    app.call('mouse', **{'from': [40, 20]})
    check('a click focuses herdr', app.state()['focus'] == 'herdr')
    width = app.state()['width'] # less than it asked for on a small screen
    app.call('mouse', window=1, **{'from': [round(width * 0.8), 500]})
    check(f'a click focuses VS Code ({round(width)} wide)', app.state()['focus'] == 'vscode', app.state()['focus'])

    # The divider.
    app.call('mouse', window=1, **{'from': [round(width * 0.42) - 3, 400], 'to': [round(width / 2), 400]})
    check('the divider moves', app.wait(lambda: abs(app.state()['ratio'] - 0.5) < 0.01, 2), app.state()['ratio'])
    saved = lambda: json.load(open(app.path('home/.config/spaceherd/state.json')))
    check('and is remembered', abs(saved()['terminalWidth'] - 0.5) < 0.01, saved())

    # Reveal in Finder, links and drags.
    app.js(f"window.open('spaceherd://reveal?path=' + encodeURIComponent('{app.path('home/proj/README.md')}'))")
    app.js("window.open('https://example.com/x')")
    log = []
    app.wait(lambda: log.extend(app.call('log')) or len(log) >= 2, 3)
    check('Reveal in Finder', f'reveal {app.path("home/proj/README.md")}' in log, log)
    check('links open in the browser', 'open https://example.com/x' in log, log)
    row = "[...document.querySelectorAll('.explorer-folders-view .monaco-list-row')].find(r => r.textContent.includes('README.md'))"
    app.wait(lambda: app.js(f'return !!{row}') is True, 10)
    app.js(f"const r = {row}; const e = new DragEvent('dragstart', {{ bubbles: true, cancelable: true, dataTransfer: new DataTransfer() }}); r.dispatchEvent(e)")
    check('a drag from the Explorer has its files', app.wait(lambda: 'README.md' in app.state()['dragged'], 3), app.state()['dragged'])
    app.call('menu', title='Focus Terminal')
    app.call('drop', vscode=True, text='README.md')
    check('and drops a relative path on herdr', app.wait(lambda: '> README.md' in app.call('text'), 3), app.call('text')[:600])
    app.key('u', 'ctrl')

    # `spaceherd open` in a pane.
    app.run('~/.config/spaceherd/bin/spaceherd open README.md')
    check('spaceherd open opens a file', app.wait(lambda: 'README.md' in str(app.js(TABS)), 15), app.js(TABS))

    # Other spaces.
    app.herdr('workspace', 'create', '--cwd', app.path('home/other'), '--focus')
    check('a space without VS Code gives herdr the window', app.wait(lambda: not app.state()['open'], 5))
    check('and the keyboard', app.state()['focus'] == 'herdr', app.state()['focus'])
    check('and dragged files, over the hidden VS Code too', app.call('drag_target', x=0.8) == 'herdr', app.call('drag_target', x=0.8))
    app.key('e', 'ctrl', 'cmd')
    check('Ctrl+Cmd+E turns it on there', app.wait(lambda: len(app.state()['views']) == 2, 5), app.state())
    check('it loads', app.wait(lambda: app.js(READY) is True and 'other' in app.state()['active'], 30))
    first = json.loads(app.herdr('workspace', 'list'))
    ids = [w['workspace_id'] for w in (first.get('result') or first)['workspaces']]
    target = lambda x: app.call('drag_target', x=x)
    check('a dragged file goes to the VS Code that shows', target(0.8) == f'local:{ids[1]}', target(0.8))
    app.herdr('workspace', 'focus', ids[0])
    app.wait(lambda: 'home%2Fproj' in app.state()['active'], 5)
    check('also to an older one', target(0.8) == f'local:{ids[0]}', (target(0.8), ids))
    check('and to herdr on its side', target(0.2) == 'herdr', target(0.2))
    times = []
    for i in range(6):
        app.herdr('workspace', 'focus', ids[i % 2])
        t = time.time()
        folder = 'proj' if i % 2 == 0 else 'other'
        app.wait(lambda: f'home%2F{folder}' in app.state()['active'], 5)
        times.append(round((time.time() - t) * 1000))
    check('switching keeps both views', len(app.state()['views']) == 2 and 'README.md' in str(app.js(TABS, key=f'local:{ids[0]}')), app.state())
    print('      switched after herdr in', times, 'ms')
    check('each view has an extension host', app.wait(lambda: app.extension_hosts() == 2, 10), app.extension_hosts())
    # One that hasn't connected to its page yet would stay behind.
    time.sleep(5)
    app.call('idle')
    check('idle views close', app.wait(lambda: len(app.state()['views']) == 1, 5), app.state()['views'])
    check('and so does its extension host', app.wait(lambda: app.extension_hosts() == 1, 8), app.extension_hosts())
    app.key('e', 'ctrl', 'cmd')
    check('turning it off closes the view', app.wait(lambda: not app.state()['views'], 5), app.state())
    check('no extension host is left', app.wait(lambda: app.extension_hosts() == 0, 8), app.extension_hosts())
    check('quits cleanly', app.stop() == 0)

    # The next start.
    check('starts again', app.start())
    app.herdr('workspace', 'focus', ids[0])
    check('the space still has VS Code', app.wait(lambda: app.state()['open'] and app.js(READY) is True, 30), app.state())
    check('with its open files', app.wait(lambda: 'README.md' in str(app.js(TABS)), 10), app.js(TABS))

    # Unsaved text survives quitting straight after typing it.
    app.key('right', 'ctrl', 'cmd')
    check('Ctrl+Cmd+Right focuses it after a restart', app.state()['focus'] == 'vscode', app.state()['focus'])
    check('the editor gets the keyboard once it is there', app.wait(lambda: 'inputarea' in str(app.js('return document.activeElement.className')), 10))
    app.wait(lambda: app.extension_hosts() == 1, 10)
    time.sleep(5)
    for k in 'qzq':
        app.key(k)
    check('typing after a restart', app.wait(lambda: 'qzq' in str(app.js(EDITOR)), 5), (str(app.js(EDITOR))[:200], app.js('return document.activeElement.className')))
    check('quits with unsaved text', app.stop() == 0)
    check('quitting ends the extension host', app.wait(lambda: app.extension_hosts() == 0, 8), app.extension_hosts())
    on_disk = open(app.path('home/proj/README.md')).read() + open(app.path('home/proj/src/app.py')).read()
    check('starts once more', app.start())
    check('the unsaved text is back, or was saved', app.wait(lambda: app.js(READY) is True and 'qzq' in str(app.js(EDITOR)), 30), (str(app.js(EDITOR))[:200], 'qzq' in on_disk))
finally:
    app.cleanup()
finish()
