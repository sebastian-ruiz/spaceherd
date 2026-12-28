# Developing spaceherd

The apps are in `macos/` (Swift) and `linux/` (Zig, GTK), and share `core/`
(Zig). Each folder's README says how to build, run and test it.

`src/` is the Electron app they replaced after 0.1.10. It isn't released any
more. Some of it is still in use: the `spaceherd` command, the VS Code
extension, the update signatures, and the behaviour the core's tests compare
with. `npm install && npm start` still runs it.

## Releasing

Releases need the update signing key as the `UPDATE_SIGNING_KEY` Actions
secret (*Settings → Secrets and variables → Actions*): the Ed25519 private key
whose public half is in `src/main/update-signature.js`. Keep a backup of it:
installed apps only accept updates signed with that key. A new key means
everyone reinstalls once by hand.

Set the version in `native/VERSION`, update `native/RELEASE.md` (the release's
text), commit, then tag and push:

```sh
git tag v0.2.0 && git push origin main v0.2.0
```

The *Native* workflow (`.github/workflows/native.yml`) builds and tests every
push to `main`: a universal Mac app, and a `.deb` for amd64 and arm64 that is
tested on Ubuntu 24.04 and 26.04 and Debian 13. For a tag it also publishes a
GitHub Release, with a `.sig` signature for each update file.

The release also has the feeds that the Electron app reads
(`scripts/electron-feed.js`), so that 0.1.10 and before can update to it.

## App icon

The app icon is `build/icon.svg`. After changing it, `npm run icon` renders
`build/icon.png`, which the builds use.

## Demo video

`scripts/demo/demo.sh start` opens spaceherd with made-up projects and
scripted agents, using its own herdr, VS Code server data and config in
`~/spaceherd-demo`, so nothing from your own setup shows. `demo.sh reset`
stops it and deletes that folder.

On macOS, `scripts/demo/record.sh` does the rest: it clicks through the demo,
records the window and writes an MP4 (see the script for what it needs).
Videos aren't kept in the repo: drag the MP4 into README.md while editing it
on github.com, and GitHub hosts it.
