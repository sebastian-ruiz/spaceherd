#!/bin/bash
# Runs the tests against `./build.sh test`, on X11 and Wayland, in parallel.
# They need herdr, code, Xvfb, openbox, weston, xdotool, xclip, wl-clipboard
# and ImageMagick, and use their own copies of everything (test/fixture.py).
cd "$(dirname "$0")"
out=$(mktemp -d); trap 'rm -rf "$out"' EXIT
jobs=()
for t in ${@:-herdr spaces vscode views updates}; do
  for w in 0 1; do
    WAYLAND=$w python3 test/test_$t.py > "$out/$t-$w" 2>&1 & jobs+=($!)
  done
done
code=0
for j in "${jobs[@]}"; do wait "$j" || code=1; done
for f in "$out"/*; do echo "== ${f##*/} (0: X11, 1: Wayland)"; cat "$f"; done
exit $code
