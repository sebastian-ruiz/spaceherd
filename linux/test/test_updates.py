# Updating from the menu, with a stand-in for apt and a release of our own.
import sys; sys.dont_write_bytecode = True
import json, os, shutil, signal, subprocess, time
from fixture import APP, HERE, App, check, finish

a = App(65, vscode=False)
# D-Bus stays for the app that starts after this one.
a.command = ['sh', '-c', f'"{APP}"; sleep 60']
arch = {'x86_64': 'amd64', 'aarch64': 'arm64'}[os.uname().machine]
name = f'Spaceherd-Native-9.1.0-linux-{arch}.deb'
a.write('new.deb', 'the new version')
# "Installs" by keeping a copy. The new app gets the same socket for the tests.
a.write('bin/pkexec', f'#!/bin/sh\necho "$@" > "{a.path("asked")}"\nfor f; do :; done\ncp "$f" "{a.path("installed")}"\nrm -f "$TEST_SOCKET"\n', 0o755)
server = subprocess.Popen([shutil.which('node'), os.path.join(HERE, '..', '..', 'core', 'test', 'release.js'), a.path('new.deb'), name, '9.1.0'], stdout=subprocess.PIPE, text=True)


def pids():
    out = subprocess.run(['pgrep', '-f', f'^{APP}'], capture_output=True, text=True).stdout.split()
    found = []
    for p in out:
        try:
            if a.root in open(f'/proc/{p}/environ').read():
                found.append(p)
        except OSError:
            pass  # it just ended
    return found


try:
    release = json.loads(server.stdout.readline())
    a.env.update(TEST_UPDATE_URL=release['url'], TEST_UPDATE_KEY=release['key'], TMPDIR=a.path('home'))
    a.start()
    check('the menu shows the new version', a.wait(lambda: a.state()['update'] == 'Update to Spaceherd 9.1.0…'), a.state()['update'])
    a.call('menu', name='update')
    check('it downloads and offers to restart', a.wait(lambda: a.state()['update'] == 'Restart to Update to 9.1.0'), a.state()['update'])
    check('with a dialog', a.wait(lambda: 'alert Spaceherd 9.1.0 is ready to install.' in ' '.join(a.call('log'))))
    old = pids()
    # Enter chooses Restart, the dialog's default.
    check('that has the keyboard', a.wait(lambda: a.state()['focus'] == 'GtkButton'), a.state()['focus'])
    time.sleep(0.4)  # it fades in
    a.key('Return')
    process, a.process = a.process, None
    check('apt installs the file', a.wait(lambda: os.path.exists(a.path('installed')) and open(a.path('installed')).read() == 'the new version'))
    asked = open(a.path('asked')).read()
    check('through the password prompt', asked.startswith('/usr/bin/apt-get install -y') and asked.strip().endswith(name), asked)
    check('and spaceherd starts again', a.wait(lambda: set(pids()) - set(old) and 'spaces' in a.call('text'), 20), (old, pids(), open(a.path('app.log')).read()[-800:]))
    check('nothing is left behind', a.wait(lambda: not [f for f in os.listdir(a.path('home')) if 'update' in f]), os.listdir(a.path('home')))
    try:
        a.call('quit')
    except (OSError, ValueError):
        pass
    a.wait(lambda: not pids())
finally:
    server.kill()
    if not a.process:
        os.killpg(process.pid, signal.SIGTERM)
        process.wait()
    a.cleanup()
finish()
