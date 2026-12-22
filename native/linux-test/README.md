# herdr and VS Code in Ghostty's Linux app: test build

Throwaway Linux build from step 2 of [the plan](../PLAN.md): Ghostty 1.4.0's
GTK app with a small patch that adds a divider and a WebKitGTK pane for VS Code.
Not part of the shipped app. It runs in an ARM64 container with virtual X11 and
Wayland displays and no GPU.

```sh
docker build -t spaceherd-wktest ../webkit-test/linux
docker build -t spaceherd-linux-test .
docker run -d --name spaceherd-linux-test --cap-add=SYS_ADMIN \
  --security-opt seccomp=unconfined --security-opt apparmor=unconfined \
  --security-opt systempaths=unconfined -v "$PWD:/w:ro" \
  spaceherd-linux-test sleep infinity
docker exec spaceherd-linux-test bash /w/build.sh
docker exec spaceherd-linux-test bash /w/test.sh
```

The looser security options are for WebKit's own sandbox, so only open trusted
content. The tests save pictures of each display in the container's `/tmp`.

What `ghostty-1.4.0.patch` changes (Ghostty is MIT, Copyright (c) 2024 Mitchell
Hashimoto, Ghostty contributors):

- A divider with the terminal on the left and VS Code (`SPACEHERD_URL`) on the
  right. New tabs and splits are off, and their buttons are gone.
- No window-wide shortcuts. Ghostty's would otherwise win over VS Code's: its
  command palette opened on Ctrl+Shift+P with VS Code focused.
- WebKit's `WebLocksAPI` is off, and the settings are passed when the view is
  created. Changed after that, the page still crashes when a webview opens.
- `spaceherd-paste.js` repairs pastes from apps that offer text only as
  `UTF8_STRING` or `text/plain;charset=utf-8`, which VS Code otherwise ignores.

Ghostty also takes Ctrl+Enter (fullscreen); `start.sh` unbinds it in the config.
