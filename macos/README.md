# Spaceherd for macOS

The native Mac app: herdr in Ghostty's own terminal, and each space's VS Code
beside it in the system's WebKit. Step 4 of [the plan](../native/PLAN.md). What
it does with spaces, machines and alerts comes from the [shared core](../core/README.md).

It uses the same `~/.config/spaceherd` as the Electron app, and has its own app
ID, so both can be installed. It isn't signed with an Apple Developer ID.

## Building and testing

Building needs an Apple silicon Mac with macOS 14 or later, Xcode 26 with its Metal
Toolchain (`xcodebuild -downloadComponent MetalToolchain`), Zig 0.17.1 and a
checkout of Ghostty's `v1.4.0` tag.

```sh
export GHOSTTY=~/src/ghostty ZIG=~/zig-0.17.1/zig
./build.sh           # build/SpaceherdDev.app, the development version
./build.sh release   # build/Spaceherd Native.app
./build.sh test      # build/Spaceherd Test.app
./test.sh            # tests it, in about a minute; needs herdr, VS Code and node
```

`UNIVERSAL=1 ./build.sh release && ./package.sh` makes the `.dmg` and `.zip` of a
release, for Intel Macs too. Only release builds look for updates.

The tests use their own home folder, herdr, VS Code server and clipboard. The
first run downloads VS Code's server into `build/vscode-cli`, and can fail while
that lasts. The test app listens on a local port that lets the tests control it;
the other builds have none of that code.

## Differences from the Electron app

- Fonts, colours and keys come from your Ghostty config. `fontFamily`,
  `fontSize` and `macOptionIsMeta` in spaceherd's config still win over it;
  `fontWeight` isn't supported.
- VS Code's own browser storage starts empty: open tabs, layout and settings
  made inside the Electron app don't carry over. `vscodeUserSettings` does apply.
- Local ports for SSH machines are 1000 higher, so both apps can run at once.
- With both running, `spaceherd open` opens the file in both, and the
  Electron app can overwrite folders pinned in this one.

## Files

- `App.swift`: window, divider, menus, shortcuts, notifications
- `Terminal.swift`: Ghostty's terminal as a view: keys, input methods, mouse,
  links, drops
- `CodeViews.swift`: a web view per space, downloads and dialogs
- `Core.swift`: the shared core's C interface
- `Testing.swift`: the tests' way in, in the test build only
- `../core/web/`: scripts that run inside VS Code's pages
