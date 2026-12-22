#!/bin/bash
# Builds SpaceherdDev.app; with `release` Spaceherd.app, and with `test` a copy
# the tests can control. Each has its own app ID, so they can run side by side.
#   GHOSTTY=~/src/ghostty ZIG=~/zig-0.17.1/zig ./build.sh [release|test]
# GHOSTTY is a checkout of Ghostty's v1.4.0 tag. Needs Xcode 26 and its Metal
# Toolchain (xcodebuild -downloadComponent MetalToolchain).
set -euo pipefail
cd "$(dirname "$0")"
: "${GHOSTTY:?set GHOSTTY to a checkout of the v1.4.0 tag}"
zig="${ZIG:-zig}"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

kit="$GHOSTTY/macos/GhosttyKit.xcframework/macos-arm64"
if [ ! -d "$kit" ]; then
  (cd "$GHOSTTY" && "$zig" build -Doptimize=ReleaseFast -Demit-xcframework=true \
    -Dxcframework-target=native -Demit-macos-app=false -Dsentry=false)
fi
(cd ../core && "$zig" build -Doptimize=ReleaseSafe -Dtarget=aarch64-macos.14.0 -Dcompiler-rt=false --prefix ../macos/build/core)

id=io.github.sebastian-ruiz.spaceherd.native flags=()
case "${1:-dev}" in
  dev) name=SpaceherdDev id=$id.dev ;;
  release) name=Spaceherd ;;
  test) name="Spaceherd Test" id=$id.test flags=(-D TESTING) ;;
  *) echo "usage: build.sh [release|test]" >&2; exit 1 ;;
esac
version=$(sed -n 's/^  "version": "\(.*\)",$/\1/p' ../package.json)
app="build/$name.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/web" build/module
cp build/core/include/spaceherd.h build/module/
printf 'module SpaceherdCore { header "spaceherd.h" export * }\n' > build/module/module.modulemap

frameworks=()
for f in Carbon Metal QuartzCore CoreText IOSurface UniformTypeIdentifiers GameController WebKit UserNotifications; do frameworks+=(-framework "$f"); done
xcrun swiftc -swift-version 5 -O -target arm64-apple-macos14.0 -module-name Spaceherd ${flags[@]+"${flags[@]}"} \
  -I "$kit/Headers" -I build/module Sources/*.swift "$kit/libghostty-internal.a" build/core/lib/libspaceherd.a -lc++ \
  "${frameworks[@]}" -o "$app/Contents/MacOS/Spaceherd"

sed -e "s/@NAME@/$name/; s/@ID@/$id/; s/@VERSION@/$version/" Info.plist > "$app/Contents/Info.plist"
cp ../core/web/*.js "$app/Contents/Resources/web/"
cp ../LICENSE THIRD-PARTY.md "$app/Contents/Resources/"
# Ghostty finds its themes through the terminfo entry next to them.
mkdir "$app/Contents/Resources/ghostty"
cp -R "$GHOSTTY/zig-out/share/ghostty/themes" "$app/Contents/Resources/ghostty/"
cp -R "$GHOSTTY/zig-out/share/terminfo" "$app/Contents/Resources/"
if [ ! -f build/icon.icns ] || [ ../build/icon.png -nt build/icon.icns ]; then
  set=build/icon.iconset
  mkdir -p "$set"
  for s in 16 32 128 256 512; do
    sips -z $s $s ../build/icon.png --out "$set/icon_${s}x$s.png" >/dev/null
    sips -z $((s * 2)) $((s * 2)) ../build/icon.png --out "$set/icon_${s}x$s@2x.png" >/dev/null
  done
  iconutil -c icns "$set" -o build/icon.icns
fi
cp build/icon.icns "$app/Contents/Resources/"
codesign --force --sign - "$app"
echo "built macos/$app"
