# herdr in Ghostty's terminal: test app

Throwaway macOS app from step 2 of [the plan](../PLAN.md): one libghostty
surface in a plain AppKit window, taking commands as JSON on `127.0.0.1`. Not
part of the shipped app. `main.swift` adapts its input handling from Ghostty's
macOS app (MIT, Copyright (c) 2024 Mitchell Hashimoto, Ghostty contributors).

Needs Xcode 26 with the Metal Toolchain (`xcodebuild -downloadComponent
MetalToolchain`), Zig 0.17 and a checkout of Ghostty's `v1.4.0` tag.

```sh
GHOSTTY=~/src/ghostty ZIG=~/zig-0.17.1/zig ./build.sh

./run.sh 47992 /usr/bin/python3 "$PWD/probe.py" plain mouse &
python3 test_keys.py

./run.sh 47994 "$(command -v herdr)" &
GTPORT=47994 python3 test_herdr.py
GTPORT=47994 python3 -c "from g import *; call(op='quit')"
./run.sh - herdr server stop
```

`run.sh` gives herdr its own config, state and socket under `build/`, and drops
the environment, so a herdr you're already running isn't touched. The app has a
stand-in clipboard, but herdr itself copies with `pbcopy`, so copy-on-select is
turned off.
