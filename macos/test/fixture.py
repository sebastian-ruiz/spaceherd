# Runs the test build with its own home folder, herdr and VS Code server, so the
# ones you use aren't touched. TEST_DIR sets where the folder goes (its path
# must be short: it holds unix sockets).
import json, os, shutil, signal, socket, subprocess, sys, tempfile, time

HERE = os.path.dirname(os.path.abspath(__file__))
APP = os.path.join(HERE, '..', 'build', 'Spaceherd Test.app', 'Contents', 'MacOS', 'Spaceherd')
# VS Code's server is a large download, so it is kept.
CLI = os.path.join(HERE, '..', 'build', 'vscode-cli')
HERDR = shutil.which('herdr')
# RUN_WITH='arch -x86_64' tests the Intel half of a universal build.
RUN_WITH = os.environ.get('RUN_WITH', '').split()
CODE = shutil.which('code')


def free_port():
    s = socket.socket()
    s.bind(('127.0.0.1', 0))
    port = s.getsockname()[1]
    s.close()
    return port


class App:
    def __init__(self, config=None, vscode=True):
        self.root = os.path.realpath(tempfile.mkdtemp(prefix='sm-', dir=os.environ.get('TEST_DIR', '/tmp')))
        self.port, self.vscode_port = 0, free_port()
        p = self.path
        for d in ('home/.config/herdr', 'home/.config/spaceherd', 'home/proj/src', 'home/other', 'state', 'bin', 'zsh', 's'):
            os.makedirs(p(d))
        self.write('home/.config/herdr/config.toml', 'onboarding = false\n[ui]\ncopy_on_select = false\n[ui.sound]\nenabled = false\n[terminal]\nkitty_graphics = true\n')
        self.write('zsh/.zshrc', "PROMPT='%1~ > '\nunset HISTFILE\n")
        self.write('home/proj/src/app.py', '\n'.join(f'line_{i} = {i}' for i in range(1, 61)) + '\n')
        self.write('home/proj/README.md', '# Project\n')
        self.write('home/other/other.txt', 'other\n')
        env = {
            'HOME': p('home'), 'USER': os.environ['USER'], 'LOGNAME': os.environ['USER'], 'LANG': 'en_US.UTF-8', 'TERM': 'xterm-256color',
            'SHELL': '/bin/zsh', 'ZDOTDIR': p('zsh'), 'XDG_STATE_HOME': p('state'), 'PATH': f'{p("bin")}:/usr/bin:/bin:/usr/sbin:/sbin', 'COLORTERM': 'truecolor',
        }
        self.herdr_env = env
        # The app starts herdr through `login`, which resets HOME: set all here.
        assigned = ' '.join(f"'{k}={v}'" for k, v in env.items())
        self.write('bin/herdr', f'#!/bin/sh\nif [ "$1 $2" = "machine list" ]; then echo "[]"; exit; fi\n/usr/bin/env | /usr/bin/grep ^HERDR_ > "{p("inherited")}"\nexec /usr/bin/env -i {assigned} TERM_PROGRAM="$TERM_PROGRAM" "{HERDR}" "$@"\n', 0o755)
        # herdr copies with pbcopy, which would be your clipboard.
        self.write('bin/pbcopy', f'#!/bin/sh\ncat > "{p("copied")}"\n', 0o755)
        # The login shell PATH is read from.
        self.write('bin/loginshell', '#!/bin/sh\nexec /bin/sh -c "$2"\n', 0o755)
        # The real `code`, with the server and extensions kept apart.
        if vscode:
            self.write('bin/code', f'#!/bin/sh\nexport VSCODE_CLI_DATA_DIR="{os.path.abspath(CLI)}"\ncommand=$1; shift\nexec "{CODE}" "$command" --server-data-dir "{p("server")}" "$@"\n', 0o755)
        self.write('home/.config/spaceherd/config.json', json.dumps({
            'herdr': {'command': p('bin/herdr')},
            'machines': [{'id': 'local', 'type': 'local', 'hostnames': [socket.gethostname()], 'vscodePort': self.vscode_port, 'vscodeServerDataDir': p('server')}],
            **(config or {}),
        }))
        self.env = {**env, 'SHELL': p('bin/loginshell'), 'SPACEHERD_SOCKET_DIR': p('s'),
                    # As when it is opened from a herdr pane.
                    'HERDR_ENV': '1', 'HERDR_PANE_ID': 'w9:p9', 'HERDR_SOCKET_PATH': p('no.sock'), 'HERDR_BIN_PATH': '/none'}
        self.process = None

    def path(self, *parts):
        return os.path.join(self.root, *parts)

    def write(self, name, text, mode=0o644):
        with open(self.path(name), 'w') as f:
            f.write(text)
        os.chmod(self.path(name), mode)

    def start(self):
        self.port = free_port()
        self.env['TEST_PORT'] = str(self.port)
        self.log = open(self.path('app.log'), 'a')
        self.process = subprocess.Popen([*RUN_WITH, APP], env=self.env, cwd=self.root, stdout=self.log, stderr=self.log)
        return self.wait(lambda: '> ' in self.call('text') and 'spaces' in self.call('text'), 20)

    def call(self, op, **args):
        s = socket.create_connection(('127.0.0.1', self.port), timeout=float(os.environ.get("CALL_TIMEOUT", 40)))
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

    def key(self, name, *mods):
        special = {'enter': ('\r', 36), 'tab': ('\t', 48), 'backspace': ('\x7f', 51), 'escape': ('\x1b', 53), 'left': ('\uf702', 123), 'right': ('\uf703', 124), 'down': ('\uf701', 125), 'up': ('\uf700', 126)}
        codes = {c: i for i, c in enumerate('asdfhgzxcv')} | dict(b=11, q=12, w=13, e=14, r=15, y=16, t=17, o=31, u=32, i=34, p=35, l=37, j=38, k=40, n=45, m=46)
        codes |= {'1': 18, '2': 19, '3': 20, '4': 21, '6': 22, '5': 23, '=': 24, '9': 25, '7': 26, '-': 27, '8': 28, '0': 29, ' ': 49, '/': 44, '.': 47, ',': 43}
        raw, code = special.get(name) or (name, codes[name.lower()])
        ch = chr(ord(raw) & 31) if 'ctrl' in mods and raw.isalpha() else raw.upper() if 'shift' in mods else raw
        return self.call('key', ch=ch, raw=raw, code=code, mods=mods)

    def type(self, text):
        self.call('commit', s=text)

    def run(self, command):
        """Types a command in the focused pane."""
        self.type(command)
        self.key('enter')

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
                self.process.kill()
                print('the app did not quit')
        code = self.process.returncode if self.process else None
        self.process = None
        return code

    def servers(self):
        """This app's VS Code server processes, as (pid, group, command)."""
        rows = []
        for line in subprocess.run(['ps', '-axo', 'pid=,pgid=,command='], capture_output=True, text=True).stdout.splitlines():
            pid, group, command = line.split(None, 2)
            rows.append((int(pid), int(group), command))
        groups = {group for _, group, command in rows if 'serve-web' in command and f'--port {self.vscode_port} ' in command + ' '}
        return [r for r in rows if r[1] in groups and r[1] != os.getpgrp()]

    def extension_hosts(self):
        return sum('--type=extensionHost' in command for _, _, command in self.servers())

    def report(self):
        """Prints what the app warned about, for a failed test."""
        lines = [l for l in open(self.path('app.log'), errors='replace').read().split('\n') if l.strip() and 'DMABUF' not in l]
        print('\n'.join(['      the app\'s log:', *lines[-12:]]))

    def cleanup(self):
        self.stop()
        if failed or sys.exc_info()[0]:
            self.report()
        self.herdr('server', 'stop')
        # VS Code's server outlives the app by design. It is a process group.
        for group in {group for _, group, _ in self.servers()}:
            os.killpg(group, signal.SIGTERM)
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
