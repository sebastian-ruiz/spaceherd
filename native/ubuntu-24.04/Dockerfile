# Builds the Linux app for Ubuntu 24.04 with its own GTK. ARM64, like the tests.
FROM ubuntu:24.04
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
  build-essential pkg-config meson ninja-build gettext git curl ca-certificates xz-utils python3 python3-gi \
  gobject-introspection libgirepository1.0-dev sassc patchelf file libglib2.0-dev libgdk-pixbuf-2.0-dev \
  libfreetype-dev libfontconfig-dev libfribidi-dev libthai-dev libgraphene-1.0-dev libepoxy-dev libdrm-dev \
  libexpat1-dev libffi-dev wayland-protocols libxkbcommon-dev libx11-dev libxext-dev libxi-dev libxrandr-dev \
  libxcursor-dev libxdamage-dev libxfixes-dev libxinerama-dev libxft-dev libxrender-dev libxcb-render0-dev \
  libxcb-shm0-dev libtiff-dev libjpeg-dev libpng-dev libappstream-dev libxml2-utils glslc libwebkitgtk-6.0-dev \
  libbz2-dev libonig-dev \
  xvfb xdotool openbox dbus-x11 xclip imagemagick weston wl-clipboard procps fonts-dejavu-core \
  libgl1-mesa-dri libegl1 ncurses-term nodejs zip zsh
RUN curl -sSfLo /tmp/z.tar.xz https://ziglang.org/download/0.17.1/zig-aarch64-linux-0.17.1.tar.xz && echo 'a1546d5646eb184437918d6635ca6b762a0e889eac09cef720ee7a1ed3fe7795  /tmp/z.tar.xz' | sha256sum -c && tar xf /tmp/z.tar.xz -C /opt && ln -s /opt/zig-aarch64-linux-0.17.1/zig /usr/local/bin/zig && rm /tmp/z.tar.xz
RUN curl -sSfLo /usr/local/bin/herdr https://github.com/herdrdev/herdr/releases/download/v0.9.5/herdr-linux-aarch64 && echo '17d7536f2da50859523680ef279dffcac8e4a235f4e46fe8da6c2ec44141897c  /usr/local/bin/herdr' | sha256sum -c && chmod +x /usr/local/bin/herdr
RUN git clone -q --depth 1 --branch v0.20.0 https://gitlab.gnome.org/GNOME/blueprint-compiler.git /opt/blueprint && printf '#!/usr/bin/python3\nimport sys; sys.path.insert(0,"/opt/blueprint")\nfrom blueprintcompiler import main\nmain.main("0.20.0",None,None)\n' > /usr/local/bin/blueprint-compiler && chmod +x /usr/local/bin/blueprint-compiler
RUN git clone -q --depth 1 --branch v1.4.0 https://github.com/ghostty-org/ghostty.git /src
# VS Code's command line tool, for the tests.
RUN curl -sSfL 'https://update.code.visualstudio.com/latest/cli-linux-arm64/stable' | tar xz -C /usr/local/bin
RUN useradd -m u && mkdir -p /z/out /opt/spaceherd && ln -s /opt/spaceherd/bin /z/out/bin && chown -R u:u /src /z /opt/spaceherd
USER u
