#!/bin/bash
# Makes the files of a release in build/dist, from `UNIVERSAL=1 ./build.sh
# release`: a .dmg to install, and the .zip the updater downloads.
set -euo pipefail
cd "$(dirname "$0")"
app="build/Spaceherd Native.app" dist=build/dist
name="Spaceherd-Native-$(cat ../native/VERSION)-mac"
[ "$(lipo -archs "$app/Contents/MacOS/Spaceherd")" = "x86_64 arm64" ] || { echo "not a universal build" >&2; exit 1; }
rm -rf "$dist" build/dmg
mkdir -p "$dist" build/dmg
ditto -c -k --keepParent "$app" "$dist/$name.zip"
ditto "$app" "build/dmg/Spaceherd Native.app"
ln -s /Applications build/dmg/Applications
# hdiutil now and then finds its own new image busy.
for try in 1 2 3; do
  hdiutil create -quiet -ov -volname "Spaceherd Native" -srcfolder build/dmg -fs HFS+ -format UDZO "$dist/$name.dmg" && break
  [ $try -lt 3 ] && sleep 5
done
rm -rf build/dmg
ls -l "$dist"
test -s "$dist/$name.dmg"
