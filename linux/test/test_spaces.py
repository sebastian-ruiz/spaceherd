# Spaces, the theme, notifications, restarting herdr, and the menu.
import sys; sys.dont_write_bytecode = True
from fixture import *

app = App(62, {'notifications': {'system': 'always', 'events': ['blocked', 'done', 'herdr']}}, vscode=False)
try:
    check('starts', app.start())
    text = lambda: app.call('text')
    app.run('cd ~/proj && clear')
    app.herdr('workspace', 'create', '--cwd', app.path('home/other'), '--focus')
    check('follows herdr to another space', app.wait(lambda: app.state()['title'].startswith('other'), 5), app.state()['title'])
    check('dark by default', app.state()['dark'] is True)
    app.run("printf '\\033[48;2;250;250;250m\\033[2J'; sleep 4; printf '\\033[0m\\033[2J'")
    check('the window turns light with herdr', app.wait(lambda: app.state()['dark'] is False, 6))
    check('and dark again', app.wait(lambda: app.state()['dark'] is True, 10))

    # An agent that needs input, in the space that isn't showing.
    snapshot = json.loads(app.herdr('workspace', 'list'))
    first = (snapshot.get('result') or snapshot)['workspaces'][0]['workspace_id']
    panes = json.loads(app.herdr('pane', 'list'))
    pane = next(p['pane_id'] for p in (panes.get('result') or panes)['panes'] if p['workspace_id'] == first)
    app.call('log')
    for status in ('working', 'blocked'):
        app.herdr('pane', 'report-agent', pane, '--source', 'test', '--agent', 'claude', '--state', status)
        time.sleep(2)
    log = [l for l in app.call('log') if l.startswith('notify')]
    check('notifies when an agent needs input', len(log) == 1 and 'needs your input' in log[0], log)
    check('and counts it for the dock', app.state()['badge'] == 1, app.state()['badge'])
    title = app.state()['title']
    app.call('clicked', machine='local', workspace=first)
    check('clicking it goes there', app.wait(lambda: app.state()['title'] != title, 5), title)

    # herdr ends and comes back.
    app.herdr('server', 'stop')
    check('says that herdr ended', app.wait(lambda: app.state()['exited'], 8), text()[:300])
    time.sleep(0.5)
    app.key('a')
    check('a key reattaches', app.wait(lambda: not app.state()['exited'] and 'spaces' in text(), 10), text()[:300])
    check('with the keyboard', app.wait(lambda: app.state()['focus'] == 'herdr', 3), app.state()['focus'])
    time.sleep(0.5)
    app.run('echo back-$((40+2))')
    check('and it works', app.wait(lambda: 'back-42' in text(), 5), text()[:600])

    # The menu.
    entry = app.path('home/.local/share/applications/io.github.sebastian-ruiz.spaceherd.native.test.desktop')
    if os.path.exists('/usr/share/applications/' + os.path.basename(entry)):
        check('no need for a desktop entry, the package has one', not app.call('menu', name='desktop-entry'))
    else:
        check('creates a desktop entry', app.call('menu', name='desktop-entry') and app.wait(lambda: os.path.exists(entry), 3))
        check('that names this app', f'Exec="{os.path.realpath(APP)}"' in open(entry).read(), open(entry).read())
        check('and says so', any('Added' in l for l in app.call('log')))
    check('SIGTERM quits cleanly', app.terminate() == 0)
finally:
    app.cleanup()
finish()
