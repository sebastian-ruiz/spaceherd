#!/bin/bash
# In the container, after libs.sh: builds the patched Ghostty into /opt/spaceherd.
set -e; P=/opt/spaceherd
export PKG_CONFIG_PATH=$P/lib/pkgconfig GI_TYPELIB_PATH=$P/lib/girepository-1.0 XDG_DATA_DIRS=$P/share:/usr/local/share:/usr/share LD_LIBRARY_PATH=$P/lib ZIG_GLOBAL_CACHE_DIR=/z/global ZIG_LOCAL_CACHE_DIR=/z/cache
# 24.04's bzip2 has no pkg-config file.
printf 'Name: bzip2\nDescription: bzip2\nVersion: 1.0.8\nLibs: -lbz2\nCflags:\n' > $P/lib/pkgconfig/bzip2.pc
cd /src; git reset -q --hard; git clean -fdq; git apply /n/linux-test/ghostty-1.4.0.patch
zig build -Doptimize=ReleaseFast -Dcpu=baseline -Dversion-string=1.4.0 -Demit-docs=false -fsys=fontconfig -fsys=freetype -fsys=harfbuzz -fsys=libpng -fsys=zlib -fno-sys=gtk4-layer-shell --prefix $P
# The program finds our libraries by itself, also for what they load (RPATH,
# not RUNPATH). LD_LIBRARY_PATH would leak into every shell herdr starts.
patchelf --force-rpath --set-rpath '$ORIGIN/../lib' $P/bin/ghostty
if env -u LD_LIBRARY_PATH ldd $P/bin/ghostty | grep 'not found'; then exit 1; fi
