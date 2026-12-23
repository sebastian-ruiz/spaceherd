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

`./build.sh release` builds Spaceherd rather than SpaceherdDev. They have their own app IDs, so both can run.

**Ubuntu 24.04** has an older GTK. [ubuntu-24.04](../native/ubuntu-24.04) builds a newer one, which goes into the
app's own `lib` folder:

```
sudo apt install patchelf
LIBS=/opt/spaceherd/lib GHOSTTY=… ./build.sh      # with PKG_CONFIG_PATH and so on, as in ubuntu-24.04/build.sh
```

**Ubuntu 23.10 and later** only let programs with an AppArmor profile use the sandbox WebKitGTK runs pages in. Without
it, VS Code's side can't start, and the app says so. The build writes a profile for where it put the app:

```
sudo cp build/SpaceherdDev/share/doc/spaceherd/apparmor /etc/apparmor.d/spaceherd-dev
sudo apparmor_parser -r /etc/apparmor.d/spaceherd-dev
```

This follows Ubuntu's own profiles for WebKit apps, but hasn't been tried yet: the tests run in containers.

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
clipboard and home folder. `APP` names the program if `PREFIX` was set. The test build takes commands on a socket; the
others don't have that code.
