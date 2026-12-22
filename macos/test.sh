#!/bin/bash
# Runs the tests against `./build.sh test`, two at a time. They need herdr and
# VS Code, and use their own copies of everything (test/fixture.py).
cd "$(dirname "$0")"
out=$(mktemp -d); trap 'rm -rf "$out"' EXIT
python3 test/test_herdr.py > "$out/herdr" 2>&1 & a=$!
python3 test/test_vscode.py > "$out/vscode" 2>&1 & b=$!
wait $a; ra=$?; wait $b; rb=$?
cat "$out/herdr" "$out/vscode"
exit $((ra | rb))
