#!/bin/bash
# Builds SpaceherdDev on Linux; with `release` Spaceherd, and with
# `test` a copy the tests can look inside. Each has its own app ID, so they can
# run side by side. Spaceherd has the ID of the Electron app, which it replaces.
#   GHOSTTY=~/src/ghostty ZIG=~/zig-0.17.1/zig ./build.sh [release|test]
# GHOSTTY is a checkout of Ghostty's v1.4.0 tag; it is copied, not changed.
# PREFIX is where the app goes (default: build/<name>), and INSTALLED where it
# will be once a package is installed (default: PREFIX). With LIBS set to a
# folder of our own GTK (libs.sh), the app looks for libraries there.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd); repo=$(dirname "$here")
: "${GHOSTTY:?set GHOSTTY to a checkout of the v1.4.0 tag}"
zig="${ZIG:-zig}"
work="${WORK:-$here/build}"

id=io.github.sebastian-ruiz.spaceherd.native testing=false updates=false
case "${1:-dev}" in
  dev) name=SpaceherdDev id=$id.dev ;;
  release) name=Spaceherd id=io.github.sebastian-ruiz.spaceherd updates=true ;;
  test) name="Spaceherd Test" id=$id.test testing=true ;;
  *) echo "usage: build.sh [release|test]" >&2; exit 1 ;;
esac
prefix="${PREFIX:-$work/${name// /}}"
installed="${INSTALLED:-$prefix}"

# Ghostty's source, with our patch and files.
src="$work/ghostty"
[ -d "$src" ] || { mkdir -p "$work"; cp -a "$GHOSTTY" "$src"; }
for f in src/apprt/gtk/class/application.zig src/build/SharedDeps.zig; do cp "$GHOSTTY/$f" "$src/$f"; done
patch -s -d "$src" -p1 < "$here/ghostty-1.4.0.patch"
rm -rf "$src/spaceherd" "$src/src/apprt/gtk/spaceherd"
mkdir -p "$src/spaceherd/src/main" "$src/spaceherd/src/vscode-extension" "$src/spaceherd/core" "$src/src/apprt/gtk/spaceherd/web"
cp -a "$repo/core/src" "$src/spaceherd/core/"
cp "$repo/src/main/spaceherd-cli.sh" "$src/spaceherd/src/main/"
cp "$repo"/src/vscode-extension/{package.json,extension.js} "$src/spaceherd/src/vscode-extension/"
cp "$here"/src/*.zig "$src/src/apprt/gtk/spaceherd/"
cp "$repo"/core/web/*.js "$here/src/paste.js" "$src/src/apprt/gtk/spaceherd/web/"
cp "$repo/build/icons/512x512.png" "$src/src/apprt/gtk/spaceherd/icon.png"
cat > "$src/src/apprt/gtk/spaceherd/options.zig" <<Z
pub const name = "$name";
pub const app_id = "$id";
pub const testing = $testing;
pub const updates = $updates;
pub const version = "$(cat "$repo/native/VERSION")";
Z

# The system's font libraries: a bundled fontconfig clashes with GTK's.
stage="$work/stage"
rm -rf "$stage"
(cd "$src" && "$zig" build -Doptimize="${OPTIMIZE:-ReleaseFast}" -Dcpu=baseline -Dversion-string=1.4.0 -Demit-docs=false \
  -fsys=fontconfig -fsys=freetype -fsys=harfbuzz -fsys=libpng -fsys=zlib ${LIBS:+-fno-sys=gtk4-layer-shell} --prefix "$stage")

mkdir -p "$prefix"/{bin,share/ghostty,share/applications,share/doc/spaceherd}
install -m755 "$stage/bin/ghostty" "$prefix/bin/spaceherd"
cp -a "$stage/share/ghostty/themes" "$prefix/share/ghostty/"
cp -a "$stage/share/terminfo" "$prefix/share/"
if [ -n "${LIBS:-}" ]; then
  [ "$LIBS" -ef "$prefix/lib" ] || { mkdir -p "$prefix/lib"; cp -a "$LIBS"/lib*.so.* "$prefix/lib/"; }
  cp -a "$stage"/lib/libgtk4-layer-shell.so* "$prefix/lib/"
  # RPATH, not RUNPATH, so that it counts for what our libraries load too.
  # LD_LIBRARY_PATH would leak into every shell herdr starts.
  patchelf --force-rpath --set-rpath '$ORIGIN/../lib' "$prefix/bin/spaceherd"
fi
for s in 16 32 48 128 256 512; do
  install -Dm644 "$repo/build/icons/${s}x$s.png" "$prefix/share/icons/hicolor/${s}x$s/apps/$id.png"
done
sed -e "s|@NAME@|$name|; s|@ID@|$id|g; s|@EXEC@|$installed/bin/spaceherd|" "$here/spaceherd.desktop" > "$prefix/share/applications/$id.desktop"
sed -e "s|@NAME@|$id|g; s|@EXEC@|$installed/bin/spaceherd|" "$here/spaceherd.apparmor" > "$prefix/share/doc/spaceherd/apparmor"
cp "$repo/LICENSE" "$here/THIRD-PARTY.md" "$prefix/share/doc/spaceherd/"
if ldd "$prefix/bin/spaceherd" | grep 'not found'; then exit 1; fi
echo "built $prefix"
