# Ubuntu 24.04 with what building and testing the package needs, and our own
# GTK. See README.md.
FROM ubuntu:24.04
RUN apt-get update -q && apt-get install -y -q --no-install-recommends curl ca-certificates
COPY setup.sh zig.sh libs.sh /setup/
RUN bash /setup/setup.sh && bash /setup/setup.sh test && bash /setup/libs.sh && rm -rf /tmp/spaceherd-libs
RUN useradd -m u
USER u
