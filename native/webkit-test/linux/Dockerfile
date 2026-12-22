FROM ubuntu:26.04
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends python3-gi gir1.2-webkit-6.0 gir1.2-gtk-4.0 xvfb xdotool openbox dbus-x11 xclip imagemagick x11-apps curl ca-certificates git fonts-dejavu-core libgl1-mesa-dri libegl1 procps libsecret-1-0
RUN curl -sSfL 'https://update.code.visualstudio.com/latest/cli-linux-arm64/stable' | tar xz -C /usr/local/bin
RUN useradd -m u
USER u
WORKDIR /home/u
