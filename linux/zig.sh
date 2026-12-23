#!/bin/bash
# zig.sh NAME SHA256 FILE: downloads Zig from one of its mirrors, as ziglang.org
# asks automated downloads to. The hash is ours, so any mirror will do.
name=$1 hash=$2 file=$3
sum() { if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi | cut -d' ' -f1; }
for mirror in https://zig.chainsafe.dev https://pkg.hexops.org/zig https://zig.vortan.dev/zig https://fs.liujiacai.net/zigbuilds https://zig.tilok.dev https://ziglang.org/download/0.17.1; do
  echo "downloading $name from $mirror"
  curl -sSfL --connect-timeout 15 --speed-limit 200000 --speed-time 20 --max-time 240 -o "$file" "$mirror/$name?source=ci" || continue
  [ "$(sum "$file")" = "$hash" ] && exit 0
  echo "wrong hash" >&2
done
exit 1
