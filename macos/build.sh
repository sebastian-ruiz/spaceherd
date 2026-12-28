#!/bin/bash
# Builds SpaceherdDev.app; with `release` Spaceherd.app, and with
# `test` a copy the tests can control. Each has its own app ID, so they can run
# side by side. Spaceherd.app has the ID of the Electron app, which it replaces.
#   GHOSTTY=~/src/ghostty ZIG=~/zig-0.17.1/zig ./build.sh [release|test]
# GHOSTTY is a checkout of Ghostty's v1.4.0 tag. Needs Xcode 26 and its Metal
# Toolchain (xcodebuild -downloadComponent MetalToolchain). With UNIVERSAL=1 the
# app is for Intel Macs too.
set -euo pipefail
cd "$(dirname "$0")"
: "${GHOSTTY:?set GHOSTTY to a checkout of the v1.4.0 tag}"
zig="${ZIG:-zig}"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

if [ -n "${UNIVERSAL:-}" ]; then
  archs=(arm64 x86_64) kits=(macos-arm64_x86_64) target=universal
else
  archs=(arm64) kits=(macos-arm64 macos-arm64_x86_64) target=native
fi
find_kit() {
  kit=
  for k in "${kits[@]}"; do [ -z "$kit" ] && [ -d "$GHOSTTY/macos/GhosttyKit.xcframework/$k" ] && kit="$GHOSTTY/macos/GhosttyKit.xcframework/$k"; done
  [ -n "$kit" ]
}
if ! find_kit; then
  (cd "$GHOSTTY" && "$zig" build -Doptimize=ReleaseFast -Demit-xcframework=true \
    -Dxcframework-target=$target -Demit-macos-app=false -Dsentry=false)
  find_kit
fi

id=io.github.sebastian-ruiz.spaceherd.native flags=()
case "${1:-dev}" in
  dev) name=SpaceherdDev id=$id.dev ;;
  release) name=Spaceherd id=io.github.sebastian-ruiz.spaceherd flags=(-D UPDATES) ;;
  test) name="Spaceherd Test" id=$id.test flags=(-D TESTING) ;;
  *) echo "usage: build.sh [release|test]" >&2; exit 1 ;;
esac
version=$(cat ../native/VERSION)
app="build/$name.app"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/web" build/module
cp ../core/include/spaceherd.h build/module/
printf 'module SpaceherdCore { header "spaceherd.h" export * }\n' > build/module/module.modulemap

frameworks=()
for f in Carbon Metal QuartzCore CoreText IOSurface UniformTypeIdentifiers GameController WebKit UserNotifications; do frameworks+=(-framework "$f"); done
programs=()
for arch in "${archs[@]}"; do
  (cd ../core && "$zig" build -Doptimize=ReleaseSafe -Dtarget="${arch/arm64/aarch64}-macos.14.0" -Dcompiler-rt=false --prefix "../macos/build/core-$arch")
  out="build/spaceherd-${1:-dev}-$arch"
  xcrun swiftc -swift-version 5 -O -target "$arch-apple-macos14.0" -module-name Spaceherd ${flags[@]+"${flags[@]}"} \
    -I "$kit/Headers" -I build/module Sources/*.swift "$kit"/*ghostty-internal.a "build/core-$arch/lib/libspaceherd.a" -lc++ \
    "${frameworks[@]}" -o "$out"
  programs+=("$out")
done
lipo -create "${programs[@]}" -output "$app/Contents/MacOS/Spaceherd"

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
