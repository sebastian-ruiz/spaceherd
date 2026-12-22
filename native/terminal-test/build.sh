#!/bin/bash
# Builds GhosttyKit from a Ghostty 1.4.0 checkout, then the test app.
#   GHOSTTY=~/src/ghostty ZIG=~/zig-0.17.1/zig ./build.sh
set -euo pipefail
cd "$(dirname "$0")"; here=$PWD
: "${GHOSTTY:?set GHOSTTY to a checkout of the v1.4.0 tag}"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
kit="$GHOSTTY/macos/GhosttyKit.xcframework/macos-arm64"
if [ ! -d "$kit" ]; then
  (cd "$GHOSTTY" && "${ZIG:-zig}" build -Doptimize=ReleaseFast -Demit-xcframework=true \
    -Dxcframework-target=native -Demit-macos-app=false -Dsentry=false)
fi
mkdir -p "$here/build"
frameworks=()
for f in Carbon Metal QuartzCore CoreText IOSurface UniformTypeIdentifiers GameController; do frameworks+=(-framework "$f"); done
xcrun swiftc -swift-version 5 -O -I "$kit/Headers" main.swift "$kit/libghostty-internal.a" -lc++ "${frameworks[@]}" -o build/gterm
