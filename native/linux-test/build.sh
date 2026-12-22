#!/bin/bash
# In the container: patches Ghostty in /src and builds /z/out/bin/ghostty.
# The system font libraries are needed: a bundled fontconfig clashes with GTK's.
export ZIG_GLOBAL_CACHE_DIR=/z/global ZIG_LOCAL_CACHE_DIR=/z/cache
cd /src && git reset -q --hard && git clean -fdq && git apply /w/ghostty-1.4.0.patch && zig build -Doptimize=ReleaseFast -Dcpu=baseline -Dversion-string=1.4.0 -Demit-docs=false -fsys=fontconfig -fsys=freetype -fsys=harfbuzz -fsys=libpng -fsys=zlib --prefix /z/out
