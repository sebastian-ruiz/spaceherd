#!/bin/bash
# In the container: starts VS Code's server, then runs both tests on X11 and Wayland.
export PYTHONDONTWRITEBYTECODE=1; rm -rf /tmp/{cfg,st,ca,da}[12][12] # VS Code remembers a file was last a preview
mkdir -p ~/project; cd ~/project; printf '# Hello\n\nSome *markdown* text.\n' > README.md; printf 'console.log(1);\n' > index.js
[ -s ~/token ] || (umask 077; head -c16 /dev/urandom | od -An -tx1 | tr -d ' \n' > ~/token)
code serve-web --host 127.0.0.1 --port 47990 --connection-token-file ~/token --accept-server-license-terms --server-data-dir ~/server >/dev/null 2>&1 & srv=$!
export SPACEHERD_URL="http://127.0.0.1:47990/?tkn=$(cat ~/token)&folder=$HOME/project"
# The first start downloads the server, and shows a page saying so meanwhile.
until curl -s -m 60 -L -c /tmp/jar -b /tmp/jar "$SPACEHERD_URL" | grep -q workbench; do sleep 1; done; cd /w
pair() { # X11 display, Wayland display, test, command...
  x=$1 y=$2 t=$3; shift 3; bash start.sh $x "$@" & WL=1 bash start.sh $y "$@" & sleep 14
  N=$x python3 $t > /tmp/o$x 2>&1 & a=$!; N=$y python3 $t > /tmp/o$y 2>&1 & wait $a $!
  echo "== $t, X11"; cat /tmp/o$x; echo "== $t, Wayland"; cat /tmp/o$y; pkill -x ghostty; pkill -x weston; pkill Xvfb; sleep 1; }
pair 11 12 test_keys.py python3 /w/probe.py plain mouse
pair 21 22 test_herdr.py herdr
pkill -x herdr; kill $srv
