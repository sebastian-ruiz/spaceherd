# Native spaceherd for macOS and Linux, built the way Ghostty is

**Goal:** native apps with herdr in Ghostty's own terminal on the left and VS Code in a web view on the right, doing what the Electron app does now.

## How Ghostty does it
- One shared Zig core (terminal, fonts, renderer, pty) and a separate native app per system.
- **macOS:** the core is built as a library, and a Swift/AppKit app (about 34,000 lines) uses it.
- **Linux:** a GTK4/libadwaita app in Zig (about 27,000 lines) is compiled together with the core. There is no Linux library: the embedding API only accepts Mac and iOS views, and the GTK terminal widget depends on Ghostty's own application class.

## Approach
- **Shared core in Zig, `core/`:** config and state, herdr client, machines (SSH, `serve-web`), space switching, link and drop parsing. Swift calls it through a small C API; the Linux app imports it directly. Same `config.json` and `state.json` as today.
- **macOS, `macos/`:** our own Swift app embedding GhosttyKit, with adapted surface code from Ghostty's app (MIT). VS Code runs in WKWebView.
- **Linux, `linux/`:** a small patch set on Ghostty's GTK app: one window with one terminal, our divider and VS Code pane, and tabs and splits off. It has its own name and app ID.
- Pin both to one Ghostty release (1.4.0) and upgrade on purpose. The Electron app stayed releasable until the native apps replaced it.

## Steps
1. **Prove VS Code in WebKit: passes on both** (tested 22 Dec 2026 with VS Code 1.151.1, unmodified).
   - macOS 15.7 (WKWebView): editing, shortcuts, clipboard, themes, Marketplace, previews, notebooks and saved settings work. Loads in about 2 s, switches between four live views in 25-84 ms.
   - Needed on macOS 15: a small injected script, because its WebKit lacks the CSS anchor positioning VS Code uses to place webviews. Safari 26 has a related open bug (vscode #332765), so test macOS 26 too.
   - Linux (WebKitGTK 2.52.6, Ubuntu 26.04, X11 in a container): editing, themes, previews and view switching (63-72 ms) work. The 2024 blank editor did not appear.
   - Needed on Linux: create the view with WebKit's `WebLocksAPI` setting off; changing it later isn't enough. Otherwise webviews kill the page (WebKit bug 322329, fixed upstream in October). Also a small injected script for pastes from apps that offer text only as `UTF8_STRING` or `text/plain;charset=utf-8`.
   - Close a view by navigating it to a blank page first; its extension host then stops at once.
   - Extension installs and notebook output work on Linux too (output stays hidden until the folder is trusted, as VS Code intends).
   - Still open on both: dragging files out, IME and memory (0.6-1.1 GB per view on macOS). A real GPU on Linux.
2. **Prove the terminal: passes on both** (tested 22 Dec 2026 with Ghostty 1.4.0, unmodified, and herdr 0.9.5).
   - herdr runs in a GhosttyKit surface in our own Swift window. Typing, Shift+Enter, Ctrl and Alt keys, paste, clicks, wheel, resizing, composed text and Kitty images all work. The app used 69 MB and almost no CPU when idle.
   - Building needs Zig 0.17 and Xcode's separate Metal Toolchain download (705 MB); the library takes about 90 seconds.
   - herdr holds the mouse, so Cmd+click on a link has to be handled by us, as the Electron app does now. Cmd+Shift+click already works for plain URLs.
   - Images need `kitty_graphics = true` in herdr's config; it is off by default.
   - Still open: a real input method (composed text was simulated) and trackpad scrolling.
   - Linux: herdr and VS Code run side by side in Ghostty's GTK app with a small patch, on X11 and Wayland (Ubuntu 26.04, ARM64 container, no GPU). Keys, mouse, paste, Kitty images, focus, divider and VS Code previews work.
   - Ghostty's window-wide shortcuts beat VS Code's, so the patch removes them; the terminal still handles its own. Ctrl+Enter must be unbound.
   - Ubuntu 24.04 passes the same tests on X11 and Wayland, with seven newer libraries of our own beside the app ([how](../linux/README.md#the-deb)).
   - Building on Linux needs blueprint-compiler 0.20 (Ubuntu 26.04 has 0.19) and the system's font libraries; Ghostty's bundled copy clashes with GTK's.
   - Still open on Linux: a real desktop with a GPU, including idle CPU with VS Code's Welcome page open, x86-64, and a real input method.
3. **Shared core, with tests: done** (22 Dec 2026, in [`core/`](../core/README.md)).
   - Space switching, folders, links, drops, shortcuts, alerts, saved machines, SSH, VS Code's servers and the `code` command, in Zig with a C interface for Swift.
   - The same inputs give the same results as the JavaScript: 9,925 cases, and thousands of random sessions of 30 steps. A live test runs it against real herdr servers with stand-ins for SSH and VS Code, on macOS and Ubuntu 24.04.
   - Still open: a real SSH machine, which the live test only imitates. What runs inside VS Code's pages (user settings, Quick Open) and updates belong to the apps, so to steps 4 to 6.
4. **macOS app: done** (22 Dec 2026, in [`macos/`](../macos/README.md)).
   - Window, divider, focus, menus, a view per space, shortcuts, links, drops, notifications, Dock badge, `spaceherd open`, user settings, and reading the Ghostty config.
   - Tests drive the real app with throwaway herdr and VS Code servers. Switching between two live spaces takes 55-120 ms after herdr switches.
   - WebKit needed one more fix: VS Code dropped its last changes to open tabs and layout when a page closed, so the app makes it finish saving first. Unsaved text survives quitting.
   - User settings are written before VS Code first loads, so it no longer reloads once at the start, which left an extra extension host running.
   - SSH machines use other local ports than the Electron app, so both can run at once.
   - Still open: a real SSH machine, a real input method, trackpad scrolling, drags by hand, real notifications, macOS 26 and Intel Macs. `fontWeight` isn't supported.
5. **Linux app: built and tested in containers, not yet on a real desktop** (23 Dec 2026, in [`linux/`](../linux/README.md)).
   - Ghostty's GTK app with a small patch, and our own window around one of its terminal widgets. It has the Mac app's features, on Wayland and X11.
   - Tests drive the real app with real key presses and mouse movements on both, on Ubuntu 24.04 (with our own GTK) and 26.04. Switching between two live spaces takes 50-110 ms after herdr switches.
   - Ubuntu 23.10 and later block WebKit's sandbox for programs without an AppArmor profile, which would end the whole app. The app now checks first and says what to do, and the build writes a profile like the ones Ubuntu ships for its own WebKit apps. The `.deb` has to install it.
   - herdr starts directly rather than through a shell: for a shell command on Linux, Ghostty 1.4.0 reads memory it already freed.
   - Still open: a real desktop with a GPU, x86-64, the AppArmor profile, a real input method, real notifications and the dock's count, a real SSH machine, and typing right after dragging a file from VS Code on Wayland (the test compositor keeps the keyboard until the next click).
6. **Ship: built, not released yet** (23 Dec 2026).
   - One `.deb` for Ubuntu 24.04, Ubuntu 26.04 and Debian 13, about 22 MB. It carries our own GTK in `/opt/spaceherd` and installs the AppArmor profile. All tests pass with the installed package on all three (ARM64 containers).
   - A `.dmg` for macOS 14 and later, about 20 MB, for Apple silicon and Intel.
   - Updates from the menu, signed with the existing key. On macOS the app replaces itself; on Linux `apt` installs the new `.deb` after a password prompt. The same code does both, in the shared core.
   - It replaces the Electron app (decided 28 Dec 2026): it is called Spaceherd, and has the same app ID, package name and `v…` tags. On macOS the Electron app updates straight to it; a `.deb` upgrades with `apt`; the AppImage has no successor.
   - CI builds and tests every push to `main`, on macOS 26, Ubuntu 24.04 and 26.04 and Debian 13. A `v…` tag publishes a release.
   - Next: remove the Electron code from `src/` once a release has proven itself.
   - No AppImage: it would have to bring WebKitGTK itself, which looks for its helper programs in fixed places, and it can't install the AppArmor profile.

## Risks
- **WebKitGTK is still the weaker side.** Try the Linux app on a real desktop with a GPU before shipping it.
- **VS Code updates can break WebKit.** Microsoft tests VS Code for the web with WebKit, but webview bugs still get through. Run our step 1 checks against each new VS Code version.
- **Keep Microsoft's VS Code server.** Open-source builds (code-server, openvscode-server) could be patched by us, but can't use Microsoft's Marketplace or extensions such as Remote SSH.
- **If WebKit fails:** embed Chromium (CEF), on Linux only if macOS passes. That adds a large download, and fitting it into GTK4 on Wayland is hard, so it gets its own test first. Otherwise that system stays on Electron.
- **Tauri doesn't avoid this:** its stable version uses the same WebKit views, with GTK 3 on Linux, which can't share a process with Ghostty's GTK 4. Its Chromium runtime is still alpha; look at it again only if we need Chromium.
- **Our own GTK on Ubuntu 24.04:** Ghostty needs GTK 4.18 and libadwaita 1.7, so we ship those and what they need: Pango, HarfBuzz, cairo, libwayland and gtk4-layer-shell, about 30 MB before compression. WebKitGTK and GLib stay Ubuntu's. We have to release fixes for ours ourselves, and test again when Ubuntu updates WebKitGTK.
- **Upkeep:** Ghostty's internals change between releases, and Zig is not yet 1.0. Expect work at each upgrade, mostly in the Linux patches.
- VS Code state kept in Electron's browser storage won't carry over.

## Done when
Every README feature works natively on both systems, and both have been used daily without going back.

## Open questions
- If VS Code fails in WebKitGTK: Chromium, or stay on Electron on Linux.
