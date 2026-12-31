# A folder opened in VS Code itself stays the space's.
import sys; sys.dont_write_bytecode = True
from urllib.parse import parse_qs, urlparse
from fixture import *

app = App({})
READY = "return !!document.querySelector('.monaco-workbench .part.editor') && document.readyState === 'complete'"
INPUT = "return document.querySelector('.quick-input-widget')?.offsetHeight ? document.querySelector('.quick-input-widget .quick-input-box input').value : null"
ROW = "return document.querySelector('.quick-input-list .monaco-list-row')?.textContent || ''"
# Why a page isn't ready. Two different start times mean that it keeps reloading.
PAGE = """const t = (ms, p) => Promise.race([p, new Promise(r => setTimeout(() => r('no answer'), ms))]);
return JSON.stringify({ started: Math.round(performance.timeOrigin), state: document.readyState, editor: !!document.querySelector('.monaco-workbench .part.editor'), scripts: document.scripts.length,
  server: await t(3000, fetch('/version').then(r => r.status, String)), text: document.body?.innerText.slice(0, 200),
  slow: performance.getEntriesByType('resource').filter(e => e.duration > 3000 || !e.responseEnd).map(e => e.name.slice(-60) + ' ' + Math.round(e.duration)).slice(0, 5) })"""
def page():
    first = app.js(PAGE)
    time.sleep(1.5)
    return folder(), app.state()['active'], first, app.js(PAGE)
folder = lambda: parse_qs(urlparse(app.state()['active'] or '').query).get('folder', [''])[0].rstrip('/')
try:
    check('starts', app.start())
    app.run('cd ~/proj && clear')
    app.wait(lambda: app.state()['title'].endswith(' — local'))
    time.sleep(2) # the core asks herdr for the pane's folder every 1.5 s
    app.key('e', 'ctrl', 'cmd')
    check('VS Code loads', app.wait(lambda: app.state()['active'] and app.js(READY) is True, 40), app.state())
    check('at the pane\'s folder', folder().endswith('home/proj'), folder())
    app.wait(lambda: app.extension_hosts() == 1, 15)
    app.key('right', 'ctrl', 'cmd')

    # File > Open Folder, by its name in the command palette.
    fill = lambda s: app.js("const i = document.querySelector('.quick-input-widget .quick-input-box input'); i.focus(); i.select(); document.execCommand('insertText', false, " + json.dumps(s) + "); return i.value")
    app.key('p', 'cmd', 'shift')
    app.wait(lambda: app.js(INPUT) == '>', 5)
    fill('>File: Open Folder...')
    check('VS Code has Open Folder', app.wait(lambda: 'Open Folder...' in str(app.js(ROW)), 10), app.js(ROW))
    app.key('enter')
    check('it asks which', app.wait(lambda: str(app.js(INPUT)).startswith('/'), 10), app.js(INPUT))
    other = app.path('home/other')
    fill(other + '/')
    time.sleep(1) # it lists the folder
    app.key('enter')
    check('VS Code opens the other folder', app.wait(lambda: folder().endswith('home/other') and app.js(READY) is True, 30), app.js(READY) is True or page())
    pinned = lambda: list(json.load(open(app.path('home/.config/spaceherd/state.json')))['pinnedFolders'].values())
    check('the space keeps it', app.wait(lambda: pinned()[0].rstrip('/').endswith('home/other'), 5), pinned())
    check('in the same view', len(app.state()['views']) == 1, app.state()['views'])
    time.sleep(5) # an extension host that hasn't connected yet would stay behind

    first = json.loads(app.herdr('workspace', 'list'))
    here = (first.get('result') or first)['workspaces'][0]['workspace_id']
    app.herdr('workspace', 'create', '--cwd', app.path('home/proj'), '--focus')
    app.wait(lambda: not app.state()['open'], 5)
    app.call('idle')
    check('the idle view closes', app.wait(lambda: not app.state()['views'], 10), app.state()['views'])
    app.herdr('workspace', 'focus', here)
    check('coming back loads that folder', app.wait(lambda: app.state()['open'] and folder().endswith('home/other') and app.js(READY) is True, 30), app.js(READY) is True or page())

    # The menu still goes back to the pane's folder.
    time.sleep(2)
    app.call('menu', title='Pin VS Code Folder to Focused Pane')
    check('pinning goes to the pane\'s folder', app.wait(lambda: folder().endswith('home/proj'), 15), folder())
    check('quits cleanly', app.stop() == 0)
finally:
    app.cleanup()
finish()
