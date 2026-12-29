# VS Code in several spaces: switching, closing and the next start.
import sys; sys.dont_write_bytecode = True
from fixture import *
from vscode import *

app = App(64, {'maxLiveViews': 2})
try:
    check('starts', app.start())
    app.run('cd ~/proj && clear')
    app.wait(lambda: app.state()['title'].startswith('proj'))
    time.sleep(2)
    app.key('ctrl+alt+shift+e')
    check('Ctrl+Alt+Shift+E turns VS Code on', app.wait(lambda: app.state()['open'] and app.js(READY) is True, 30), app.state())
    app.run('~/.config/spaceherd/bin/spaceherd open README.md')
    app.wait(lambda: 'README.md' in str(app.js(TABS)), 15)

    app.herdr('workspace', 'create', '--cwd', app.path('home/other'), '--focus')
    check('a space without VS Code gives herdr the window', app.wait(lambda: not app.state()['open'], 5))
    check('and the keyboard', app.wait(lambda: app.state()['focus'] == 'herdr', 3), app.state()['focus'])
    time.sleep(2)
    app.key('ctrl+alt+shift+e')
    check('it turns on there too', app.wait(lambda: len(app.state()['views']) == 2, 5), app.state())
    check('it loads', app.wait(lambda: app.js(READY) is True and 'other' in app.state()['active'], 30))
    first = json.loads(app.herdr('workspace', 'list'))
    ids = [w['workspace_id'] for w in (first.get('result') or first)['workspaces']]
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
    app.key('ctrl+alt+shift+e')
    check('turning it off closes the view', app.wait(lambda: not app.state()['views'], 5), app.state())
    check('no extension host is left', app.wait(lambda: app.extension_hosts() == 0, 8), app.extension_hosts())
    check('quits cleanly', app.stop() == 0)

    # The next start.
    check('starts again', app.start())
    app.herdr('workspace', 'focus', ids[0])
    check('the space still has VS Code', app.wait(lambda: app.state()['open'] and app.js(READY) is True, 30), app.state())
    check('with its open files', app.wait(lambda: 'README.md' in str(app.js(TABS)), 10), app.js(TABS))

    # Unsaved text survives quitting straight after typing it.
    app.key('ctrl+super+Right')
    check('Ctrl+Super+Right focuses it after a restart', app.wait(lambda: app.state()['focus'] == 'vscode', 3), app.state()['focus'])
    check('the editor gets the keyboard once it is there', app.wait(lambda: 'inputarea' in str(app.js('return document.activeElement.className')) or 'native-edit-context' in str(app.js('return document.activeElement.className')), 10), app.js('return document.activeElement.className'))
    app.wait(lambda: app.extension_hosts() == 1, 10)
    time.sleep(5)
    app.type('qzq')
    check('typing after a restart', app.wait(lambda: 'qzq' in str(app.js(EDITOR)), 5), (str(app.js(EDITOR))[:200], app.js('return document.activeElement.className')))
    check('quits with unsaved text', app.stop() == 0)
    check('quitting ends the extension host', app.wait(lambda: app.extension_hosts() == 0, 8), app.extension_hosts())
    check('starts once more', app.start())
    check('the unsaved text is back, or was saved', app.wait(lambda: app.js(READY) is True and 'qzq' in str(app.js(EDITOR)), 30), str(app.js(EDITOR))[:200])
finally:
    app.cleanup()
finish()
