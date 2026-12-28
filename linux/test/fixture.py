# Runs the test build on its own X display (WAYLAND=1: in a nested Wayland
# compositor), with its own home folder, D-Bus, herdr and VS Code server. Keys
# and the mouse are real, through xdotool.
import json, os, shutil, signal, socket, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
APP = os.environ.get('APP') or os.path.join(HERE, '..', 'build', 'SpaceherdTest', 'bin', 'spaceherd')
HERDR = shutil.which('herdr')
CODE = shutil.which('code')
# VS Code's server is a large download, so it is kept.
CLI = os.environ.get('VSCODE_CLI') or os.path.expanduser('~/.cache/spaceherd-test/vscode-cli')
WAYLAND = os.environ.get('WAYLAND') == '1'
SIZE = (1400, 860)


class App:
    def __init__(self, display, config=None, vscode=True):
        self.root = os.path.realpath(tempfile.mkdtemp(prefix='sl-', dir=os.environ.get('TEST_DIR', '/tmp')))
        # Its own, and not one the system gives to others: tests run at once.
        self.vscode_port = 21000 + 2 * display + WAYLAND
        self.display = f':{display + (50 if WAYLAND else 0)}'
        self.helpers, self.process, self.command = [], None, [APP]
        p = self.path
        for d in ('home/.config/herdr', 'home/.config/spaceherd', 'home/proj/src', 'home/other', 'bin', 's', 'run'):
            os.makedirs(p(d))
        os.chmod(p('run'), 0o700)
        self.write('home/.config/herdr/config.toml', 'onboarding = false\n[ui]\ncopy_on_select = false\n[ui.sound]\nenabled = false\n[terminal]\nkitty_graphics = true\n')
        self.write('home/.bashrc', "PS1='\\W > '\nunset HISTFILE\n")
        self.write('home/proj/src/app.py', '\n'.join(f'line_{i} = {i}' for i in range(1, 61)) + '\n')
        self.write('home/proj/README.md', '# Project\n')
        self.write('home/other/other.txt', 'other\n')
        self.write('bin/herdr', f'#!/bin/sh\nif [ "$1 $2" = "machine list" ]; then echo "[]"; exit; fi\n/usr/bin/env | /usr/bin/grep ^HERDR_ > "{p("inherited")}"\nSHELL=/bin/bash exec "{HERDR}" "$@"\n', 0o755)
        # The login shell PATH is read from.
        self.write('bin/loginshell', '#!/bin/sh\nexec /bin/sh -c "$2"\n', 0o755)
        # The real `code`, with the server and extensions kept apart.
        if vscode:
            self.write('bin/code', f'#!/bin/sh\nexport VSCODE_CLI_DATA_DIR="{CLI}"\ncommand=$1; shift\nexec "{CODE}" "$command" --server-data-dir "{p("server")}" "$@"\n', 0o755)
        self.write('home/.config/spaceherd/config.json', json.dumps({
            'herdr': {'command': p('bin/herdr')},
            'machines': [{'id': 'local', 'type': 'local', 'hostnames': [socket.gethostname()], 'vscodePort': self.vscode_port, 'vscodeServerDataDir': p('server')}],
            **(config or {}),
        }))
        base = {'HOME': p('home'), 'USER': 'u', 'LOGNAME': 'u', 'LANG': 'C.UTF-8', 'SHELL': '/bin/bash', 'PATH': f'{p("bin")}:/usr/local/bin:/usr/bin:/bin', 'XDG_RUNTIME_DIR': p('run'), 'DISPLAY': self.display}
        self.herdr_env = dict(base)
        self.env = {**base, 'SHELL': p('bin/loginshell'), 'SPACEHERD_SOCKET_DIR': p('s'), 'TEST_SOCKET': p('test.sock'), 'GDK_BACKEND': 'wayland' if WAYLAND else 'x11',
                    # No GPU here.
                    'LIBGL_ALWAYS_SOFTWARE': '1',
                    # As when it is opened from a herdr pane.
                    'HERDR_ENV': '1', 'HERDR_PANE_ID': 'w9:p9', 'HERDR_SOCKET_PATH': p('no.sock'), 'HERDR_BIN_PATH': '/none'}
        self.write('ghostty', 'font-size = 11\nkeybind = ctrl+shift+t=new_tab\n')
        self.env['TEST_GHOSTTY_CONFIG'] = p('ghostty')
        self.helper('Xvfb', self.display, '-screen', '0', f'{SIZE[0]}x{SIZE[1]}x24', '-nolisten', 'tcp')
        self.wait(lambda: os.path.exists(f'/tmp/.X11-unix/X{self.display[1:]}'))
        # No title bars, so that points of the window are the display's.
        self.write('openbox.xml', '<openbox_config xmlns="http://openbox.org/3.4/rc"><applications><application class="*"><decor>no</decor><position force="yes"><x>0</x><y>0</y></position></application></applications></openbox_config>')
        self.helper('openbox', '--config-file', p('openbox.xml'))
        self.wait(lambda: self.sh('xdotool get_num_desktops 2>/dev/null').strip() not in ('', '0'))
        if WAYLAND:
            self.helper('weston', '--backend=x11', '--renderer=gl', f'--width={SIZE[0]}', f'--height={SIZE[1]}', '--socket=wl', '--idle-time=0', '--shell=kiosk')
            self.wait(lambda: os.path.exists(p('run/wl')))
            self.env['WAYLAND_DISPLAY'] = self.herdr_env['WAYLAND_DISPLAY'] = 'wl'

    def helper(self, *command):
        log = open(self.path(command[0] + '.log'), 'w')
        self.helpers.append(subprocess.Popen(command, env=self.herdr_env, stdout=log, stderr=log))

    def path(self, *parts):
        return os.path.join(self.root, *parts)

    def write(self, name, text, mode=0o644):
        with open(self.path(name), 'w') as f:
            f.write(text)
        os.chmod(self.path(name), mode)

    def start(self):
        if os.path.exists(self.env['TEST_SOCKET']):
            os.unlink(self.env['TEST_SOCKET'])
        self.log = open(self.path('app.log'), 'a')
        self.process = subprocess.Popen(['dbus-run-session', '--', *self.command], env=self.env, cwd=self.root, stdout=self.log, stderr=self.log, start_new_session=True)
        # Several of these may be starting at once.
        ok = self.wait(lambda: 'spaces' in self.call('text') and ' >' in self.call('text'), 25)
        if ok and not WAYLAND:
            # Fills the display, so that points of the window are the display's.
            self.sh('xdotool search --onlyvisible --class spaceherd windowmove 0 0 windowsize 1400 860')
        ok = self.wait(lambda: self.state()['width'] >= SIZE[0] - 60 and self.state()['active_window'], 10) and ok
        if not ok:
            print('      ', self.state())
        time.sleep(0.3)
        return bool(ok)

    def call(self, op, **args):
        s = socket.socket(socket.AF_UNIX)
        s.settimeout(40)
        s.connect(self.env['TEST_SOCKET'])
        s.sendall(json.dumps({'op': op, **args}).encode())
        s.shutdown(1)
        out = b''
        while chunk := s.recv(65536):
            out += chunk
        s.close()
        return json.loads(out)

    def wait(self, test, seconds=10):
        """The first true result, or None. Waits longer than asked: computers can be slow."""
        end = time.time() + 3 * seconds
        while time.time() < end:
            if self.process and self.process.poll() is not None:
                raise SystemExit(f'the app ended: {self.process.returncode}\n' + open(self.path('app.log')).read()[-3000:])
            try:
                if r := test():
                    return r
            except (OSError, ValueError, TypeError):
                pass  # still starting, or an error instead of the state
            time.sleep(0.05)

    def herdr(self, *args):
        return subprocess.run([HERDR, *args], env=self.herdr_env, capture_output=True, text=True).stdout

    def state(self):
        return self.call('state')

    def js(self, code, **args):
        return self.call('js', code=code, **args)

    # Keys and mouse.

    def sh(self, command):
        return subprocess.run(command, shell=True, env=self.herdr_env, capture_output=True, text=True).stdout

    def key(self, *keys):
        subprocess.run(['xdotool', 'key', '--clearmodifiers', '--delay', '30', *keys], env=self.herdr_env)

    def type(self, text):
        subprocess.run(['xdotool', 'type', '--delay', '12', text], env=self.herdr_env)

    def run(self, command):
        """Types a command in the focused pane."""
        self.type(command)
        self.key('Return')

    def click(self, x, y, button=1, mod=None):
        down, up = (f'xdotool keydown {mod}; sleep .1; ', f'; sleep .1; xdotool keyup {mod}') if mod else ('', '')
        self.sh(f'xdotool mousemove {round(x) - 2} {round(y)} mousemove {round(x)} {round(y)}; {down}sleep .05; xdotool click {button}{up}')

    def click_cell(self, x, y, **args):
        self.click(*self.call('cell', x=x, y=y), **args)

    def drag(self, x, y, to_x, to_y):
        moves = ' '.join(f'mousemove {round(x + (to_x - x) * i / 10)} {round(y + (to_y - y) * i / 10)} sleep .05' for i in range(1, 11))
        self.sh(f'xdotool mousemove {round(x)} {round(y)} sleep .2 mousedown 1 sleep .2 {moves} sleep .3 mouseup 1')

    def copied(self, value=None):
        """The display's clipboard, after setting it to `value`."""
        if value is not None:
            tool = 'wl-copy' if WAYLAND else 'xclip -selection clipboard -i'
            subprocess.run(f'{tool} >/dev/null 2>&1', shell=True, env=self.herdr_env, input=value, text=True)
            time.sleep(0.3)
        return self.sh('timeout 3 wl-paste -n' if WAYLAND else 'timeout 3 xclip -selection clipboard -o')

    def snap(self, name):
        self.sh(f'import -window root {name}')

    def find(self, text):
        """Column and row of the last line with `text`."""
        for y, line in reversed(list(enumerate(self.call('text').split('\n')))):
            if text in line:
                return [line.index(text), y]

    def stop(self):
        if self.process and self.process.poll() is None:
            try:
                self.call('quit')
            except (OSError, ValueError):
                pass
            try:
                self.process.wait(20)
            except subprocess.TimeoutExpired:
                print('      its threads wait in:', self.sh(f'for p in $(pgrep -g {self.process.pid}); do cat /proc/$p/comm; cat /proc/$p/task/*/wchan; echo; done').split())
                os.killpg(self.process.pid, signal.SIGKILL)
                self.process.wait()
                print('the app did not quit')
        code = self.process.returncode if self.process else None
        self.process = None
        if code:
            print('      it ended with', code)
        return code

    def terminate(self):
        """Ends the app itself, not dbus-run-session around it."""
        self.sh(f'pkill -TERM -P {self.process.pid} -f {os.path.basename(APP)}')
        code = self.process.wait(12)
        self.process = None
        return code

    def servers(self):
        """This app's VS Code server processes, as (pid, group, command)."""
        rows = []
        for line in subprocess.run(['ps', '-axo', 'pid=,pgid=,command='], capture_output=True, text=True).stdout.splitlines():
            pid, group, command = line.split(None, 2)
            rows.append((int(pid), int(group), command))
        return [r for r in rows if self.path('server') in r[2] or 'serve-web' in r[2] and self.root in r[2]]

    def extension_hosts(self):
        """Children of this app's server, which name no folder themselves."""
        servers = {pid for pid, _, command in self.servers()}
        found = 0
        for line in subprocess.run(['ps', '-axo', 'ppid=,command='], capture_output=True, text=True).stdout.splitlines():
            parent, command = line.split(None, 1)
            found += int(parent) in servers and '--type=extensionHost' in command
        return found

    def report(self):
        """Prints what the app warned about, for a failed test."""
        lines = [l for l in open(self.path('app.log'), errors='replace').read().split('\n') if l.strip() and 'DMABUF' not in l]
        print('\n'.join(['      the app\'s log:', *lines[-12:]]))

    def cleanup(self):
        self.stop()
        if failed or sys.exc_info()[0]:
            self.report()
        self.herdr('server', 'stop')
        # VS Code's server outlives the app by design.
        for pid, _, _ in self.servers():
            try:
                os.kill(pid, signal.SIGTERM)
            except ProcessLookupError:
                pass
        for h in reversed(self.helpers):
            h.terminate()
            h.wait()
        if os.environ.get('KEEP'):
            print('kept', self.root)
        else:
            time.sleep(0.5)
            shutil.rmtree(self.root, ignore_errors=True)


failed = []


def check(name, ok, detail=''):
    print(('ok    ' if ok else 'FAIL  ') + name + ('' if ok else f'  {detail!r}'), flush=True)
    if not ok:
        failed.append(name)


def finish():
    print(f'{len(failed)} failed' if failed else 'all passed')
    sys.exit(1 if failed else 0)
