set -e
case "$(uname -s)-$(uname -m)" in
  Linux-x86_64|Linux-amd64) os=cli-alpine-x64 ;;
  Linux-aarch64|Linux-arm64) os=cli-alpine-arm64 ;;
  Linux-armv7l) os=cli-linux-armhf ;;
  Darwin-arm64) os=cli-darwin-arm64 ;;
  Darwin-x86_64) os=cli-darwin-x64 ;;
  *) echo "There's no VS Code CLI for $(uname -s) $(uname -m)" >&2; exit 1 ;;
esac
url="https://code.visualstudio.com/sha/download?build=stable&os=$os"
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
if command -v curl >/dev/null 2>&1; then curl -fsSL "$url" -o "$t/cli"
elif command -v wget >/dev/null 2>&1; then wget -qO "$t/cli" "$url"
else echo "Neither curl nor wget is installed" >&2; exit 1
fi
case "$os" in
  cli-darwin-*) (cd "$t" && unzip -q cli) ;;
  *) tar -xzf "$t/cli" -C "$t" ;;
esac
mkdir -p ~/.config/spaceherd/bin
mv "$t/code" ~/.config/spaceherd/bin/code
chmod 755 ~/.config/spaceherd/bin/code
