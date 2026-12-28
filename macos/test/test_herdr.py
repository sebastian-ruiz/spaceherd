# herdr's side: keys, mouse, pasting, links, drops, spaces and restarting.
import sys; sys.dont_write_bytecode = True
from fixture import *

PROBE = os.path.join(HERE, '..', '..', 'native', 'terminal-test', 'probe.py')
app = App({'notifications': {'system': 'always', 'events': ['blocked', 'done', 'herdr']}}, vscode=False)
try:
    check('starts', app.start())
    check('herdr doesn\'t see the pane the app was opened from', open(app.path('inherited')).read() == '', open(app.path('inherited')).read())
    text = lambda: app.call('text')
    app.run('cd ~/proj && clear')
    check('the title names the space', app.wait(lambda: app.state()['title'].endswith(' — local')), app.state())
    check('herdr has the whole window', not app.state()['open'])

    # What a program in a pane gets.
    app.run(f'python3 {PROBE} kitty mouse')
    check('probe runs', app.wait(lambda: 'READY' in text()))
    time.sleep(0.5)
    def got(act):
        lines = lambda: [l.split('got ', 1)[1].strip(' │') for l in text().split('\n') if 'got ' in l]
        n = len(lines())
        act()
        app.wait(lambda: len(lines()) > n, 3)
        time.sleep(0.1)
        return ' '.join(lines()[n:])
    def gets(name, act, *want):
        r = got(act)
        # It may arrive in more than one read.
        check(f'{name} -> {want[0]}', all(w in r or w in r.replace(' ', '') for w in want), r)
    gets('a', lambda: app.key('a'), 'a')
    gets('Shift+Enter', lambda: app.key('enter', 'shift'), '13;2u')
    gets('Ctrl+C', lambda: app.key('c', 'ctrl'), '99;5u')
    gets('Option+Left', lambda: app.key('left', 'alt'), 'b')
    # herdr passes control characters on in the form the program asked for.
    gets('Cmd+Left', lambda: app.key('left', 'cmd'), '97;5u')
    gets('Cmd+Right', lambda: app.key('right', 'cmd'), '101;5u')
    gets('Cmd+Backspace', lambda: app.key('backspace', 'cmd'), '117;5u')
    gets('Cmd+K', lambda: app.key('k', 'cmd'), '108;5u')
    gets('composed text', lambda: app.type('日本'), r'\xe6\x97\xa5\xe6\x9c\xac')
    app.call('clip', s='one\ntwo')
    gets('Cmd+V', lambda: app.key('v', 'cmd'), 'one', 'two')
    x, y = app.find('READY')
    gets('click', lambda: app.call('mouse', **{'from': [x + 3, y + 2]}), '[<0;', 'M', 'm')
    n = text().count('got ')
    for k in 'awtnd':
        app.key(k, 'cmd')
    time.sleep(0.3)
    check('Cmd+A, W, T, N and D leave herdr alone', 'READY' in text() and app.state()['focus'] == 'herdr', text())
    app.key('q')
    time.sleep(0.5)

    # Font size.
    size = app.call('size')
    app.key('=', 'cmd'); app.key('=', 'cmd')
    check('Cmd+= makes the text bigger', app.wait(lambda: app.call('size') != size, 2))
    app.key('0', 'cmd')
    check('Cmd+0 resets it', app.wait(lambda: app.call('size') == size, 2), (size, app.call('size')))

    # Links, also through a wrapped row.
    app.run('clear; echo "see https://example.com/abc, or src/app.py:42 日本 README.md now"')
    # The output, not the command as typed: the screen is cleared in between.
    app.wait(lambda: any('see https' in l for l in text().split('\n')) and '"see' not in text())
    def link(word, offset=1):
        x, y = app.find(word)
        if word == 'README.md': x += 2 # after two wide characters
        return app.call('link', x=x + offset, y=y)
    check('finds a URL', link('https')[0] == 'https://example.com/abc', link('https'))
    check('finds a path', link('src/app')[0] == 'src/app.py:42', link('src/app'))
    check('finds one after wide characters', link('README.md')[0] == 'README.md', link('README.md'))
    check('no link in a word', link('see')[0] == '', link('see'))
    print('      link lookup:', link('https')[1], 'and with wide characters', link('src/app')[1])
    x, y = app.find('https')
    app.call('mouse', mods=['cmd'], **{'from': [x + 2, y]})
    check('Cmd+click opens the URL', app.wait(lambda: 'open https://example.com/abc' in app.call('log'), 3))

    # Drops.
    app.run('clear')
    check('drops a file', app.call('drop', files=[app.path('home/proj/src/app.py'), app.path('home/other/a b')]))
    check('as paths relative to the pane', app.wait(lambda: "src/app.py '" in text() and "/home/other/a b'" in text(), 3), text()[:400])
    app.key('u', 'ctrl')

    # Selecting by dragging, right after VS Code had the focus or not.
    app.run('clear; seq 1 200000 | tail -1; echo DONE')
    check('fast output arrives', app.wait(lambda: '200000' in text() and app.find('DONE'), 10))
    # OSC 52 and notifications.
    app.run("printf '\\033]52;c;%s\\a' $(printf copied | base64)")
    copied = lambda: os.path.exists(app.path('copied')) and open(app.path('copied')).read()
    check('a program in herdr can copy', app.wait(lambda: copied() == 'copied' or app.call('clip') == 'copied', 3), app.call('clip'))

    # Spaces.
    ws = json.loads(app.herdr('workspace', 'create', '--cwd', app.path('home/other'), '--focus') or '{}')
    check('follows herdr to another space', app.wait(lambda: app.state()['title'].startswith('other'), 5), app.state()['title'])
    check('dark by default', app.call('dark') == 'dark')
    app.run("printf '\\033[48;2;250;250;250m\\033[2J'; sleep 4; printf '\\033[0m\\033[2J'")
    check('the title bar turns light with herdr', app.wait(lambda: app.state()['appearance'] == 'NSAppearanceNameAqua', 6), app.state()['appearance'])
    check('and dark again', app.wait(lambda: app.state()['appearance'] == 'NSAppearanceNameDarkAqua', 10))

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
    check('and counts it on the Dock icon', app.state()['badge'] == '1', app.state()['badge'])
    title = app.state()['title']
    app.call('clicked', machine='local', workspace=first)
    check('clicking it goes there', app.wait(lambda: app.state()['title'] != title, 5), title)

    # herdr ends and comes back.
    app.herdr('server', 'stop')
    check('says that herdr ended', app.wait(lambda: app.state()['exited'], 8), text()[:300])
    time.sleep(0.5)
    app.key('a')
    check('a key reattaches', app.wait(lambda: 'spaces' in text(), 10), text()[:300])
    check('with the keyboard', app.state()['focus'] == 'herdr')
    app.run('echo back-$((40+2))')
    check('and it works', app.wait(lambda: 'back-42' in text(), 5), text()[:600])
    check('quits cleanly', app.stop() == 0)
finally:
    app.cleanup()
finish()
