// Serves one file as a release, signed with a key of its own, for the apps'
// tests:  node release.js FILE NAME VERSION  prints {"url", "key"}.
const crypto = require('crypto');
const fs = require('fs');
const http = require('http');
const { sign } = require('../../src/main/update-signature');

const [file, name, version] = process.argv.slice(2);
const { publicKey, privateKey } = crypto.generateKeyPairSync('ed25519');
const body = fs.readFileSync(file);
const signature = sign({ version, name, sha512: crypto.createHash('sha512').update(body).digest('base64') }, privateKey);
const server = http.createServer((q, s) => {
  if (q.url === `/${name}`) return s.end(body);
  if (q.url === `/${name}.sig`) return s.end(signature);
  const assets = [name, `${name}.sig`].map((n) => ({ name: n, browser_download_url: `http://${q.headers.host}/${n}` }));
  s.end(JSON.stringify([{ tag_name: `native-v${version}`, draft: false, assets }]));
}).listen(0, '127.0.0.1', () => {
  const key = publicKey.export({ type: 'spki', format: 'der' }).subarray(-32).toString('base64');
  console.log(JSON.stringify({ url: `http://127.0.0.1:${server.address().port}/`, key }));
});
