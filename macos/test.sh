#!/bin/bash
# Runs the tests against `./build.sh test`, at the same time. They need herdr,
# VS Code and node, and use their own copies of everything (test/fixture.py).
cd "$(dirname "$0")"
out=$(mktemp -d); trap 'rm -rf "$out"' EXIT
jobs=()
for t in ${@:-herdr vscode folder updates}; do python3 test/test_$t.py > "$out/$t" 2>&1 & jobs+=($!); done
code=0
for j in "${jobs[@]}"; do wait "$j" || code=1; done
for f in "$out"/*; do
  echo "== ${f##*/}"; cat "$f"
  # In CI, show what failed on the run's page.
  if [ -n "$GITHUB_ACTIONS" ] && ! tail -1 "$f" | grep -q '^all passed'; then
    echo "::error title=${f##*/}::$( (grep '^FAIL' "$f"; tail -25 "$f") | cut -c1-300 | sed 's/%/%25/g' | awk '{printf "%s%%0A", $0}')"
  fi
done
exit $code
