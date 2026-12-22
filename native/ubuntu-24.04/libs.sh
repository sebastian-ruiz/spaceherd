#!/bin/bash
# In the container: builds the libraries Ghostty's GTK app needs and Ubuntu
# 24.04 has too old, into /opt/spaceherd. In this order, each needs the last.
set -e; P=/opt/spaceherd; mkdir -p /z/libs; cd /z/libs
get() { # URL SHA256
  f=${1##*/}; [ -f "$f" ] || for _ in 1 2 3; do curl -sSfL -C - -o "$f.part" "$1" && mv "$f.part" "$f" && break; done
  echo "$2  $f" | sha256sum -c && tar xf "$f"
}
get http://archive.ubuntu.com/ubuntu/pool/main/w/wayland/wayland_1.24.0.orig.tar.gz c6d416e207d4d80d2577c316ce1554062b37f6e8776f81f25fb4f5a3515590f7
get https://www.cairographics.org/releases/cairo-1.18.4.tar.xz 445ed8208a6e4823de1226a74ca319d3600e83f6369f99b14265006599c32ccb
get https://github.com/harfbuzz/harfbuzz/releases/download/13.2.1/harfbuzz-13.2.1.tar.xz 6695da3eb7e1be0aa3092fe4d81433a33b47f4519259c759d729e3a9a55c1429
get https://download.gnome.org/sources/pango/1.56/pango-1.56.3.tar.xz 2606252bc25cd8d24e1b7f7e92c3a272b37acd6734347b73b47a482834ba2491
get https://download.gnome.org/sources/gtk/4.18/gtk-4.18.6.tar.xz e1817c650ddc3261f9a8345b3b22a26a5d80af154630dedc03cc7becefffd0fa
get https://download.gnome.org/sources/libadwaita/1.7/libadwaita-1.7.12.tar.xz 94c41ab41c2d2188af8290ac0dbb906896cf75e76e69722c2ea2572531de3308
export PKG_CONFIG_PATH=$P/lib/pkgconfig XDG_DATA_DIRS=$P/share:/usr/local/share:/usr/share LD_LIBRARY_PATH=$P/lib PATH=$P/bin:$PATH
build() { # FOLDER OPTIONS...
  cd "/z/libs/$1"; shift; rm -rf b
  meson setup b --prefix=$P --libdir=lib --buildtype=release --wrap-mode=nodownload "$@"; ninja -C b install
}
build wayland-1.24.0 -Ddocumentation=false -Dtests=false -Ddtd_validation=false
build cairo-1.18.4 -Dtests=disabled
build harfbuzz-13.2.1 -Dtests=disabled -Ddocs=disabled -Dutilities=disabled -Dfreetype=enabled -Dcairo=enabled -Dglib=enabled -Dgobject=enabled -Dintrospection=enabled -Dicu=disabled
build pango-1.56.3 -Dintrospection=enabled -Dbuild-testsuite=false -Dbuild-examples=false -Ddocumentation=false # 1.56.4 needs a newer GLib
build gtk-4.18.6 -Dvulkan=disabled -Dmedia-gstreamer=disabled -Dprint-cups=disabled -Dintrospection=enabled -Dbuild-demos=false -Dbuild-tests=false -Dbuild-testsuite=false -Dbuild-examples=false
build libadwaita-1.7.12 -Dintrospection=enabled -Dvapi=false -Dtests=false -Dexamples=false
strip --strip-unneeded $P/lib/lib*.so.*
