# Updating from the menu, with a copy of the app and a release of our own.
import json, os, shutil, subprocess
import fixture
from fixture import App, check, finish

a = App(vscode=False)
bundle = a.path('Spaceherd Test.app')
subprocess.run(['ditto', os.path.join(fixture.HERE, '..', 'build', 'Spaceherd Test.app'), bundle], check=True)
fixture.APP = os.path.join(bundle, 'Contents', 'MacOS', 'Spaceherd')
# The new version only notes that it started: launchd opens it, so it wouldn't
# have the test's home folder.
new = a.path('new/Spaceherd Native.app/Contents')
os.makedirs(new + '/MacOS')
a.write('new/Spaceherd Native.app/Contents/MacOS/Spaceherd', f'#!/bin/sh\necho "$0" > "{a.path("started")}"\n', 0o755)
a.write('new/Spaceherd Native.app/Contents/Info.plist', '<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleExecutable</key><string>Spaceherd</string><key>CFBundleIdentifier</key><string>test.spaceherd.new</string><key>CFBundlePackageType</key><string>APPL</string><key>LSUIElement</key><true/></dict></plist>')
subprocess.run(['codesign', '--force', '--sign', '-', os.path.dirname(new)], check=True, capture_output=True)
subprocess.run(['ditto', '-c', '-k', '--keepParent', os.path.dirname(new), a.path('new.zip')], check=True)
server = subprocess.Popen([shutil.which('node'), os.path.join(fixture.HERE, '..', '..', 'core', 'test', 'release.js'), a.path('new.zip'), 'Spaceherd-Native-9.1.0-mac.zip', '9.1.0'], stdout=subprocess.PIPE, text=True)
try:
    release = json.loads(server.stdout.readline())
    a.env.update(TEST_UPDATE_URL=release['url'], TEST_UPDATE_KEY=release['key'], TMPDIR=a.path('state'))
    a.start()
    item = 'Update to Spaceherd 9.1.0…'
    check('the menu shows the new version', a.wait(lambda: a.call('menu', title=item, look=1) == 'on=false enabled=true'), a.call('menu', title=item, look=1))
    # Dialogs answer with their first button here: Restart.
    a.call('menu', title=item)
    process = a.process
    a.process = None
    check('it installs, and the app ends', process.wait(20) == 0, open(a.path('app.log')).read()[-800:])
    check('the new version starts in its place', a.wait(lambda: os.path.exists(a.path('started')) and open(a.path('started')).read().strip() == fixture.APP))
    check('nothing is left behind', not [f for f in os.listdir(a.root) + os.listdir(a.path('state')) if '.old' in f or 'update' in f], os.listdir(a.root) + os.listdir(a.path('state')))
finally:
    server.kill()
    a.cleanup()
finish()
