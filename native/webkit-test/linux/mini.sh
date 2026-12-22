#!/bin/bash
export DISPLAY=:4$1 XDG_RUNTIME_DIR=/tmp/xm$1; shift; for e in "$@"; do export "$e"; done; mkdir -p -m700 $XDG_RUNTIME_DIR; Xvfb $DISPLAY -screen 0 1000x800x24 >/dev/null 2>&1 & sleep 1
dbus-run-session python3 /w/linux/mini.py 2>&1 | grep -v -i 'mesa\|a11y\|accessib\|^$\|dbus-run'
