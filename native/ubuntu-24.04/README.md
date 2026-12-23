# The Linux app on Ubuntu 24.04

Ghostty 1.4.0's GTK app needs newer libraries than Ubuntu 24.04 has. This builds
them from source and puts them beside the app in `/opt/spaceherd`, which is how
a `.deb` for 24.04 would ship them. Nothing on the system is replaced.

| Ours | 24.04 has |
|---|---|
| GTK 4.18.6 | 4.14 |
| libadwaita 1.7.12 | 1.5 |
| Pango 1.56.3 | 1.52 |
| HarfBuzz 13.2.1 | 8.3 |
| cairo 1.18.4 | 1.18.0 |
| libwayland 1.24.0 | 1.22 |
| gtk4-layer-shell (built by Ghostty) | none |

WebKitGTK, GLib and the rest are Ubuntu's own and get its security updates. Ours
don't, so a security fix in one of these seven means a new release of the app.

```sh
docker build -t spaceherd-u24 .
docker run -d --name spaceherd-u24 --cap-add=SYS_ADMIN \
  --security-opt seccomp=unconfined --security-opt apparmor=unconfined \
  --security-opt systempaths=unconfined -v "$PWD/..:/n:ro" \
  -v "$PWD/../linux-test:/w:ro" spaceherd-u24 sleep infinity
docker exec spaceherd-u24 bash /n/ubuntu-24.04/libs.sh
docker exec spaceherd-u24 bash /n/ubuntu-24.04/build.sh
docker exec spaceherd-u24 bash /w/test.sh
```

The app itself is in [`linux`](../../linux/README.md); set `LIBS=/opt/spaceherd/lib` for its build. The tests here
are the older ones in [`linux-test`](../linux-test/README.md), which also
says why the container's security options are loose.
