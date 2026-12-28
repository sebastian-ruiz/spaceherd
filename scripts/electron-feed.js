// Writes the update feeds the Electron app (up to 0.1.10) reads, so that it finds
// this release:  node scripts/electron-feed.js dist 0.2.0
//
// On macOS it replaces itself with the app in the .zip. On Linux, where its .deb
// can't update itself, it opens the release page. The AppImage has no
// successor: its updater says that there's no file for it.
const fs = require('fs');
const path = require('path');
const { sha512File } = require('../src/main/update-signature');

async function main() {
  const [dir, version] = process.argv.slice(2);
  const feeds = {
    'latest-mac.yml': [`Spaceherd-${version}-mac-arm64.zip`, `Spaceherd-${version}-mac-x64.zip`],
    'latest-linux.yml': [`Spaceherd-${version}-linux-amd64.deb`],
    'latest-linux-arm64.yml': [`Spaceherd-${version}-linux-arm64.deb`],
  };
  for (const [feed, files] of Object.entries(feeds)) {
    let text = `version: ${version}\nfiles:\n`;
    for (const f of files) text += `  - url: ${f}\n    sha512: ${await sha512File(path.join(dir, f))}\n`;
    fs.writeFileSync(path.join(dir, feed), text);
  }
}

main().catch((err) => {
  console.error(err.message);
  process.exit(1);
});
