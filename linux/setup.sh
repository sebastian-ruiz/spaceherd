#!/bin/bash
# As root, on Ubuntu 24.04: installs what building the package needs. With
# `test`, instead installs what the tests need.
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
get() { # URL SHA256 FILE
  echo "downloading ${1##*/}"
  curl -sSfL --connect-timeout 20 --max-time 300 --retry 5 --retry-all-errors -o "$3" "$1"
  echo "$2  $3" | sha256sum -c --quiet
}
arch=$(uname -m)
apt-get update -q
if [ "${1:-}" = test ]; then
  apt-get install -y -q --no-install-recommends curl ca-certificates python3 nodejs zsh zip procps dbus-x11 xvfb xauth openbox xdotool \
    x11-utils xclip imagemagick weston wl-clipboard fonts-dejavu-core libgl1-mesa-dri libegl1 ncurses-term
  case $arch in
    x86_64) herdr=14d9e8bc8b4a9e0118d77c32266f76d461f09b40342eb23752960bd89f59929d code=x64 ;;
    aarch64) herdr=17d7536f2da50859523680ef279dffcac8e4a235f4e46fe8da6c2ec44141897c code=arm64 ;;
  esac
  get "https://github.com/herdrdev/herdr/releases/download/v0.9.5/herdr-linux-$arch" $herdr /usr/local/bin/herdr
  chmod +x /usr/local/bin/herdr
  # The newest one: users get that too.
  curl -sSfL --connect-timeout 20 --retry 5 --retry-all-errors "https://update.code.visualstudio.com/latest/cli-linux-$code/stable" | tar xz -C /usr/local/bin
  exit
fi
apt-get install -y -q --no-install-recommends \
  build-essential pkg-config meson ninja-build gettext git curl ca-certificates xz-utils python3 python3-gi dpkg-dev \
  gobject-introspection libgirepository1.0-dev sassc patchelf file libglib2.0-dev libgdk-pixbuf-2.0-dev \
  libfreetype-dev libfontconfig-dev libfribidi-dev libthai-dev libgraphene-1.0-dev libepoxy-dev libdrm-dev \
  libexpat1-dev libffi-dev wayland-protocols libxkbcommon-dev libx11-dev libxext-dev libxi-dev libxrandr-dev \
  libxcursor-dev libxdamage-dev libxfixes-dev libxinerama-dev libxft-dev libxrender-dev libxcb-render0-dev \
  libxcb-shm0-dev libtiff-dev libjpeg-dev libpng-dev libappstream-dev libxml2-utils glslc libwebkitgtk-6.0-dev \
  libbz2-dev libonig-dev
case $arch in
  x86_64) zig=3581863e3cbcfd0fce0efc682ce7e9e93da96668a977791d356a26d2a7e9b17a ;;
  aarch64) zig=a1546d5646eb184437918d6635ca6b762a0e889eac09cef720ee7a1ed3fe7795 ;;
esac
get "https://ziglang.org/download/0.17.1/zig-$arch-linux-0.17.1.tar.xz" $zig /tmp/zig.tar.xz
tar xf /tmp/zig.tar.xz -C /opt
rm /tmp/zig.tar.xz
ln -sf "/opt/zig-$arch-linux-0.17.1/zig" /usr/local/bin/zig
# 24.04's blueprint-compiler is too old for Ghostty.
get https://download.gnome.org/sources/blueprint-compiler/0.20/blueprint-compiler-0.20.0.tar.xz ec786d66f583e8296c845f1f82834d27b369f39d55a6380b34880493e22db382 /tmp/blueprint.tar.xz
mkdir -p /opt/blueprint
tar xf /tmp/blueprint.tar.xz -C /opt/blueprint --strip-components=1
rm /tmp/blueprint.tar.xz
printf '#!/usr/bin/python3\nimport sys; sys.path.insert(0,"/opt/blueprint")\nfrom blueprintcompiler import main\nmain.main("0.20.0",None,None)\n' > /usr/local/bin/blueprint-compiler
chmod +x /usr/local/bin/blueprint-compiler
