## New in 0.2.2

- A space remembers the folder you open in its VS Code with *File → Open Folder*, and comes back to it later, also after
  a restart. This works for spaces on SSH machines too. `.code-workspace` files aren't remembered.
- Fixed: VS Code could stay blank after you opened another folder in it.

## Fixed in 0.2.1

- Images dropped on herdr in a space on an SSH machine are copied to that machine, and the pane gets their path there. It
  got the path on this computer. Other kinds of files still aren't copied.
- macOS: files dropped on VS Code go to the VS Code you see. They could go to a hidden one of another space.

## Since 0.2.0: a native app

Spaceherd is now a native app. It replaces the Electron version: herdr runs in Ghostty's own terminal, and VS Code in
the system's web engine. The download is about 20 MB instead of 130 MB.

## Install

- **macOS 14 or later** (Apple silicon and Intel): open the `.dmg` and drag Spaceherd into Applications. It isn't signed
  with an Apple Developer ID, so macOS blocks the first launch: click *Open Anyway* in *System Settings → Privacy &
  Security*.
- **Ubuntu 24.04 or 26.04, and Debian 13:** `sudo apt install ./Spaceherd-<version>-linux-<amd64 or arm64>.deb`

## Updating from 0.1.10 or before

- **macOS:** choose *Update to Spaceherd…* in the app's menu. On macOS 13, stay on 0.1.10: this version doesn't start there.
- **`.deb`:** install the new `.deb` as above. It replaces the old one.
- **AppImage:** there isn't one any more, so the old app can't update itself. Install the `.deb` and delete the AppImage.

Your config, spaces, machines and pinned folders stay. These change:

- VS Code starts fresh once: its open tabs, layout and settings made inside spaceherd don't carry over.
  `vscodeUserSettings` in the config still applies.
- Fonts, colours and keys come from your Ghostty config, if you have one. `fontWeight` isn't supported any more.

## Known limits

- The Linux app is tested automatically on Ubuntu and Debian, but hasn't been used on many real desktops yet.
- Closing VS Code within a second or two of it starting can leave one of its processes running for a while.

You don't need the `.zip`, `.sig` and `.yml` files; the app uses them to update itself.
