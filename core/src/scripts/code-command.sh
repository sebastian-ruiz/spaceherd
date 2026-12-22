
set -e
begin='# >>> spaceherd: `code` in herdr panes opens files in spaceherd >>>'
end='# <<< spaceherd <<<'
found=
for f in "$HOME/.zshrc" "$HOME/.bashrc"; do
  [ -f "$f" ] || continue
  found=1
  if [ "$1" = install ]; then
    if grep -qF "$begin" "$f"; then echo "already in $f"; continue; fi
    [ -z "$(tail -c1 "$f")" ] || echo >> "$f"
    printf '%s\n%s\n%s\n' "$begin" 'code() { if [ -n "$HERDR_PANE_ID" ] && [ -x ~/.config/spaceherd/bin/spaceherd ]; then ~/.config/spaceherd/bin/spaceherd open "$@"; else command code "$@"; fi; }' "$end" >> "$f"
    echo "added to $f"
  else
    grep -qF "$begin" "$f" || continue
    tmp="$f.spaceherd-tmp"
    awk -v b="$begin" -v e="$end" '$0 == b { skip = 1; next } $0 == e { skip = 0; next } !skip' "$f" > "$tmp"
    cat "$tmp" > "$f"
    rm -f "$tmp"
    echo "removed from $f"
  fi
done
if [ -z "$found" ] && [ "$1" = install ]; then
  case "${SHELL:-}" in *zsh) f="$HOME/.zshrc" ;; *) f="$HOME/.bashrc" ;; esac
  printf '%s\n%s\n%s\n' "$begin" 'code() { if [ -n "$HERDR_PANE_ID" ] && [ -x ~/.config/spaceherd/bin/spaceherd ]; then ~/.config/spaceherd/bin/spaceherd open "$@"; else command code "$@"; fi; }' "$end" >> "$f"
  echo "added to $f (new file)"
fi
