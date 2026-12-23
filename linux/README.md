# Spaceherd for Linux

herdr on the left in [Ghostty](https://github.com/ghostty-org/ghostty)'s terminal, VS Code on the right in WebKitGTK,
on Wayland and X11. It has the same features as the [macOS app](../macos) and shares its [core](../core).

It is Ghostty 1.4.0's own GTK app with a small patch (`ghostty-1.4.0.patch`) and our files (`src/`) added: our window
instead of Ghostty's, with one terminal widget that runs herdr.

## Build

You need Zig 0.17.1, blueprint-compiler, a checkout of Ghostty's `v1.4.0` tag, and the development packages of GTK 4.18+,
libadwaita 1.7+ and WebKitGTK 6.0.

```
sudo apt install build-essential pkg-config gettext libgtk-4-dev libadwaita-1-dev libgtk4-layer-shell-dev libwebkitgtk-6.0-dev libxml2-utils
GHOSTTY=~/src/ghostty ZIG=~/zig-0.17.1/zig ./build.sh
build/SpaceherdDev/bin/spaceherd
```

`./build.sh release` builds "Spaceherd Native" rather than SpaceherdDev. They have their own app IDs, so both can run.

**Ubuntu 23.10 and later** only let programs with an AppArmor profile use the sandbox WebKitGTK runs pages in. Without
it, VS Code's side can't start, and the app says so. The `.deb` installs a profile. A build from source writes one for
where it put the app:

```
sudo cp build/SpaceherdDev/share/doc/spaceherd/apparmor /etc/apparmor.d/spaceherd-dev
sudo apparmor_parser -r /etc/apparmor.d/spaceherd-dev
```

## The `.deb`

`package.sh` makes one package for Ubuntu 24.04 and 26.04 and Debian 13. It has to run on Ubuntu 24.04, whose GTK is too old for Ghostty, so
`libs.sh` first builds newer libraries. They go next to the app in `/opt/spaceherd-native`, and nothing on the system is
replaced:

| Ours | 24.04 has |
|---|---|
| GTK 4.18.6 | 4.14 |
| libadwaita 1.7.12 | 1.5 |
| Pango 1.56.3 | 1.52 |
| HarfBuzz 13.2.1 | 8.3 |
| cairo 1.18.4 | 1.18.0 |
| libwayland 1.24.0 | 1.22 |
| gtk4-layer-shell (built by Ghostty) | none |
| libjpeg-turbo 2.1.5 (Ubuntu's own, as Debian has another version) | 2.1.5 |

WebKitGTK, GLib and the rest are Ubuntu's own and get its security updates. Ours don't, so a security fix in one of these
eight means a new release of the app.

```
docker build -t spaceherd-linux .     # setup.sh and libs.sh, in Ubuntu 24.04
docker run --rm -v "$PWD/..:/repo" -v ~/src/ghostty:/ghostty:ro -u root spaceherd-linux \
  env GHOSTTY=/ghostty /repo/linux/package.sh
```

There is no AppImage. It would have to bring WebKitGTK itself, which looks for its helper programs in fixed places, and
it couldn't install the AppArmor profile.

**Updates:** the menu shows a new version. Choosing it downloads the new `.deb`, checks its signature, and installs it
with `apt` after the system's password prompt.

## Notes

- **Config:** `~/.config/spaceherd`, as in the other apps. Fonts, colours and keys come from your Ghostty config.
  Ghostty's default keybinds are off, except for copying and pasting, as they are for tabs and splits.
- **Keys:** Ctrl+Alt+Shift+E turns VS Code on for a space, Ctrl+Super+Left and Right move between the sides, Ctrl+Q
  quits, F11 is full screen, and Ctrl+=, Ctrl+- and Ctrl+0 change the terminal's font size.
- **The dock's count** needs a dock that knows Unity's launcher API, such as Ubuntu's.
- **WebKit bug 322329:** Web Locks are turned off, as WebKitGTK 2.52 otherwise kills the page when a preview opens.
- **`command`:** herdr is started directly, not through a shell. For a shell command on Linux, Ghostty 1.4.0 reads
  memory it already freed.

## Test

`./build.sh test && ./test.sh` runs the tests on X11 (Xvfb) and Wayland (Weston), with their own herdr, VS Code server,
clipboard and home folder. `setup.sh test` installs what they need. `APP` names the program if `PREFIX` was set, or if
you installed the package that `./package.sh test` makes. The test build takes commands on a socket; the
others don't have that code.
