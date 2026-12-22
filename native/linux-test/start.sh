#!/bin/bash
# start.sh DISPLAY COMMAND...: the app on its own X display, beside SPACEHERD_URL. WL=1 for Wayland (nested weston).
n=$1; shift; export DISPLAY=:$n XDG_RUNTIME_DIR=/tmp/run$n XDG_CONFIG_HOME=/tmp/cfg$n XDG_STATE_HOME=/tmp/st$n XDG_CACHE_HOME=/tmp/ca$n XDG_DATA_HOME=/tmp/da$n PROBE_LOG=/tmp/probe$n.log GDK_BACKEND=x11 LANG=C.UTF-8
mkdir -p -m700 $XDG_RUNTIME_DIR; mkdir -p $XDG_CONFIG_HOME/{ghostty,herdr}
printf 'onboarding = false\n[ui.sound]\nenabled = false\n[terminal]\nkitty_graphics = true\n' > $XDG_CONFIG_HOME/herdr/config.toml
printf 'font-size = 11\nterm = xterm-256color\nclipboard-read = allow\nclipboard-write = allow\nconfirm-close-surface = false\ngtk-single-instance = false\nmaximize = true\nkeybind = ctrl+enter=unbind\n' > $XDG_CONFIG_HOME/ghostty/config
if [ -n "$WL" ]; then export GDK_BACKEND=wayland; fi
Xvfb $DISPLAY -screen 0 1400x900x24 >/dev/null 2>&1 & sleep 1; openbox >/dev/null 2>&1 &
if [ -n "$WL" ]; then weston --backend=x11 --renderer=gl --width=1380 --height=860 --socket=wl$n --idle-time=0 >/tmp/weston$n.log 2>&1 & sleep 2; export WAYLAND_DISPLAY=wl$n; fi
exec dbus-run-session /z/out/bin/ghostty -e "$@" > /tmp/app$n.log 2>&1
