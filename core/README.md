# Spaceherd's shared core

What the macOS and Linux apps have in common, in Zig 0.17: step 3 of
[the plan](../native/PLAN.md). It follows herdr on every machine, decides which
space's VS Code to show, starts VS Code's servers (over SSH too), and raises
alerts. It uses the same `~/.config/spaceherd` files as the Electron app.

The app draws the windows. It passes in what happens (herdr's title, clicks)
and gets events back, such as "show this space at this URL". The macOS app uses
the C interface in `include/spaceherd.h`, the Linux app imports the Zig module.

- `text.zig`: parsing and formatting, without I/O
- `config.zig`: `config.json` and `state.json`
- `core.zig`: spaces, alerts and saved machines, without network access
- `herdr.zig`, `runtime.zig`: herdr's sockets, SSH and VS Code's servers
- `updates.zig`: finds, checks and installs new versions
- `capi.zig`: the C interface
- `web/`: scripts the apps run inside VS Code's pages: user settings, Quick Open,
  dragging out, saving before a page closes, and a stand-in for the CSS anchor
  positioning that WebKit on macOS 15 lacks

SSH machines get local ports 1000 above the configured ones, and sockets go in
`/tmp/spaceherd2-<uid>`, so the native and Electron apps can run together.

## Building and testing

```sh
zig build          # zig-out/lib/libspaceherd.a and the header
zig build test     # needs node and herdr
```

`zig build test` runs five programs:

- `test/compare.js` gives the same inputs to the Electron app's JavaScript and
  to `text.zig` and `config.zig`.
- `test/settings.js` checks `web/user-settings.js` against the JSON library the
  Electron app uses.
- `test/sessions.js` plays random sessions through the Electron app's space and
  alert code and through `core.zig`. `SEED=2` gives other sessions.
- `test/updates.js` updates a small app from a local copy of the release list,
  and offers it changed and mislabelled files.
- `test/live.js` runs everything against throwaway herdr servers, with stand-ins
  for `ssh`, `code` and the download. It has its own home folder, so your herdr
  and spaceherd aren't touched.
