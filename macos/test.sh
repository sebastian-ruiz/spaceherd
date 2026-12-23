#!/bin/bash
# Runs the tests against `./build.sh test`, at the same time. They need herdr,
# VS Code and node, and use their own copies of everything (test/fixture.py).
cd "$(dirname "$0")"
out=$(mktemp -d); trap 'rm -rf "$out"' EXIT
jobs=()
for t in ${@:-herdr vscode updates}; do python3 test/test_$t.py > "$out/$t" 2>&1 & jobs+=($!); done
code=0
for j in "${jobs[@]}"; do wait "$j" || code=1; done
for f in "$out"/*; do echo "== ${f##*/}"; cat "$f"; done
exit $code
