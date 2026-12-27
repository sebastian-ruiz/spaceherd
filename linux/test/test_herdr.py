# herdr's side: keys, mouse, pasting, links and drops.
import sys; sys.dont_write_bytecode = True
from fixture import *

PROBE = os.path.join(HERE, '..', '..', 'native', 'terminal-test', 'probe.py')
app = App(61, vscode=False)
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
        time.sleep(0.25)
        return ' '.join(lines()[n:])
    def gets(name, act, *want):
        r = got(act)
        # It may arrive in more than one read.
        check(f'{name} -> {want[0]}', all(w in r or w in r.replace(' ', '') for w in want), r)
    gets('a', lambda: app.key('a'), 'a')
    gets('Shift+Enter', lambda: app.key('shift+Return'), '13;2u')
    gets('Ctrl+Enter', lambda: app.key('ctrl+Return'), '13;5u')
    gets('Ctrl+C', lambda: app.key('ctrl+c'), '99;5u')
    gets('Alt+Left', lambda: app.key('alt+Left'), '1;3D')
    gets('Ctrl+T, W and N', lambda: app.key('ctrl+t', 'ctrl+w', 'ctrl+n'), '116;5u', '119;5u', '110;5u')
    app.copied('one\ntwo')
    gets('Ctrl+Shift+V', lambda: app.key('ctrl+shift+v'), 'one', 'two')
    x, y = app.find('READY')
    gets('click', lambda: app.click_cell(x + 3, y + 2), '[<0;', 'M', 'm')
    gets('wheel', lambda: app.click_cell(x + 3, y + 2, button=5), '[<65;')
    app.key('ctrl+shift+t') # new_tab in the test's Ghostty config
    time.sleep(0.4)
    check('a tab keybind of Ghostty does nothing', 'READY' in text() and app.state()['focus'] == 'herdr', text())
    app.key('q')
    time.sleep(0.5)

    # Font size.
    size = app.state()['size']
    app.key('ctrl+equal'); app.key('ctrl+equal')
    check('Ctrl+= makes the text bigger', app.wait(lambda: app.state()['size'] != size, 2))
    app.key('ctrl+0')
    check('Ctrl+0 resets it', app.wait(lambda: app.state()['size'] == size, 2), (size, app.state()['size']))
    if not WAYLAND: # the test's compositor always has it full screen
        # By its key code: for the name, xdotool on Ubuntu 26.04 presses Alt+F11.
        app.key('95')
        check('F11 toggles full screen', app.wait(lambda: app.state()['fullscreen'], 3), app.state())
        app.key('95')
        check('and back', app.wait(lambda: not app.state()['fullscreen'], 3), app.state())
        time.sleep(0.5)

    # Links.
    app.run('clear; echo "see https://example.com/abc, or src/app.py:42 日本 README.md now"')
    # The output, not the command as typed: the screen is cleared in between.
    app.wait(lambda: any('see https' in l and '"see' not in l for l in text().split('\n')) and '"see' not in text())
    def link(word, offset=1):
        x, y = app.find(word)
        if word == 'README.md': x += 2 # after two wide characters
        return app.call('link', x=x + offset, y=y)
    check('finds a URL', link('https') == 'https://example.com/abc', link('https'))
    check('finds a path', link('src/app') == 'src/app.py:42', link('src/app'))
    check('finds one after wide characters', link('README.md') == 'README.md', link('README.md'))
    check('no link in a word', link('see') == '', link('see'))
    x, y = app.find('https')
    app.click_cell(x + 2, y, mod='ctrl')
    log = []
    check('Ctrl+click opens the URL', app.wait(lambda: log.extend(app.call('log')) or 'open https://example.com/abc' in log, 3), log)

    # Drops.
    app.run('clear')
    check('drops a file', app.call('drop', files=[app.path('home/proj/src/app.py'), app.path('home/other/a b')]))
    check('as paths relative to the pane', app.wait(lambda: "src/app.py '" in text() and "/home/other/a b'" in text(), 3), text()[:400])
    app.key('ctrl+u')

    app.run('clear; seq 1 200000 | tail -1; echo DONE')
    check('fast output arrives', app.wait(lambda: '200000' in text() and app.find('DONE'), 10))
    app.copied('before')
    app.run("printf '\\033]52;c;%s\\a' $(printf copied | base64)")
    check('a program in herdr can copy', app.wait(lambda: app.copied() == 'copied', 5), app.copied())
    app.call('busy')
    check('quits cleanly, also when always drawing', app.stop() == 0)
finally:
    app.cleanup()
finish()
