#!/bin/bash
# Runs the tests against `./build.sh test`, on X11 and Wayland, in parallel.
# They need herdr, code, Xvfb, openbox, weston, xdotool, xclip, wl-clipboard
# and ImageMagick, and use their own copies of everything (test/fixture.py).
# JOBS=n runs at most n at a time, for slow computers.
cd "$(dirname "$0")"
out=$(mktemp -d); trap 'rm -rf "$out"' EXIT
jobs=()
for t in ${@:-herdr spaces vscode views folder updates}; do
  for w in 0 1; do
    while [ "$(jobs -rp | wc -l)" -ge "${JOBS:-10}" ]; do sleep 0.2; done
    WAYLAND=$w python3 test/test_$t.py > "$out/$t-$w" 2>&1 & jobs+=($!)
  done
done
code=0
for j in "${jobs[@]}"; do wait "$j" || code=1; done
for f in "$out"/*; do
  echo "== ${f##*/} (0: X11, 1: Wayland)"; cat "$f"
  # In CI, show what failed on the run's page.
  if [ -n "$GITHUB_ACTIONS" ] && ! tail -1 "$f" | grep -q '^all passed'; then
    echo "::error title=${f##*/}::$( (grep '^FAIL' "$f"; tail -25 "$f") | cut -c1-300 | sed 's/%/%25/g' | awk '{printf "%s%%0A", $0}')"
  fi
done
exit $code
