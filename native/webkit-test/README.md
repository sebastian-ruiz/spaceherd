# VS Code in WebKit: test apps

Throwaway apps from step 1 of [the plan](../PLAN.md). They show `code serve-web`
in the system's web view and take commands (keys, clicks, JavaScript, snapshots)
as JSON on `127.0.0.1:47991`. Not part of the shipped app.

## macOS

```sh
swiftc -swift-version 5 -O mac/main.swift -o wktest
(umask 077; openssl rand -hex 16 > token)
code serve-web --host 127.0.0.1 --port 47990 --connection-token-file token \
  --accept-server-license-terms --server-data-dir "$PWD/server"
NOOCC=1 ANCHOR=../../core/web/anchor.js ./wktest
```

- `core/web/anchor.js` stands in for CSS anchor positioning, which WebKit on macOS 15
  lacks. Without it, previews, notebooks and extension pages are blank.
- `NOOCC=1` keeps the page drawing while the window is behind others.
- `h.py` has the helpers, for example
  `python3 -c "from h import *; print(opn('README.md'), ed())"`.

## Linux

`linux/Dockerfile` has WebKitGTK 6.0 and a virtual X display. Mount this folder
at `/w`. WebKit's own sandbox needs looser container settings than usual, so
only run it with trusted content: `--cap-add=SYS_ADMIN` and `--security-opt`
with `seccomp`, `apparmor` and `systempaths` each set to `unconfined`.

- `linux/app.py` is the test app. Set `OFF=WebLocksAPI`: without it, WebKitGTK
  2.52.6 kills the page when a webview opens
  ([WebKit bug 322329](https://bugs.webkit.org/show_bug.cgi?id=322329)).
- `linux/mini.sh 1 MODES=none,cache,locks,tee` shows that bug without VS Code:
  only `locks` is killed.
