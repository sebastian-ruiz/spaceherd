# Build webkit-test/linux/Dockerfile first, tagged spaceherd-wktest. ARM64, like that one.
FROM spaceherd-wktest
USER root
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends build-essential pkg-config gettext libbz2-dev libonig-dev libxml2-utils libadwaita-1-dev libgtk-4-dev libgtk4-layer-shell-dev libwebkitgtk-6.0-dev xz-utils python3 weston wl-clipboard ncurses-term
RUN curl -sSfLo /tmp/z.tar.xz https://ziglang.org/download/0.17.1/zig-aarch64-linux-0.17.1.tar.xz && echo 'a1546d5646eb184437918d6635ca6b762a0e889eac09cef720ee7a1ed3fe7795  /tmp/z.tar.xz' | sha256sum -c && tar xf /tmp/z.tar.xz -C /opt && ln -s /opt/zig-aarch64-linux-0.17.1/zig /usr/local/bin/zig && rm /tmp/z.tar.xz
RUN curl -sSfLo /usr/local/bin/herdr https://github.com/herdrdev/herdr/releases/download/v0.9.5/herdr-linux-aarch64 && echo '17d7536f2da50859523680ef279dffcac8e4a235f4e46fe8da6c2ec44141897c  /usr/local/bin/herdr' | sha256sum -c && chmod +x /usr/local/bin/herdr
# Ghostty 1.4.0 needs blueprint-compiler 0.20; Ubuntu 26.04 has 0.19.
RUN git clone -q --depth 1 --branch v0.20.0 https://gitlab.gnome.org/GNOME/blueprint-compiler.git /opt/blueprint && printf '#!/usr/bin/python3\nimport sys; sys.path.insert(0,"/opt/blueprint")\nfrom blueprintcompiler import main\nmain.main("0.20.0",None,None)\n' > /usr/local/bin/blueprint-compiler && chmod +x /usr/local/bin/blueprint-compiler
RUN git clone -q --depth 1 --branch v1.4.0 https://github.com/ghostty-org/ghostty.git /src && mkdir /z && chown -R u:u /src /z
USER u
