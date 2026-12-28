#!/bin/bash
# Makes the .deb for Ubuntu 24.04 and Debian 13 or later, on Ubuntu 24.04 and after libs.sh, in
# build/dist. With `test` it's the test build, as spaceherd-native-test.
#   DEPS=/opt/spaceherd-deps GHOSTTY=~/src/ghostty ./package.sh [test]
# The app goes to /opt with our own GTK next to it. The AppArmor profile lets
# it use WebKit's sandbox (see README.md).
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
deps="${DEPS:-/opt/spaceherd-deps}" work="${WORK:-$here/build}"
case "${1:-release}" in
  # Not "spaceherd" for the profile: upgrading from the Electron app deletes that.
  release) package=spaceherd profile=spaceherd-app title=Spaceherd ;;
  test) package=spaceherd-native-test profile=spaceherd-native-test title=Spaceherd-Test ;;
  *) echo "usage: package.sh [release|test]" >&2; exit 1 ;;
esac
version=$(cat "$here/../native/VERSION") arch=$(dpkg --print-architecture)
root="$work/$package" app="/opt/$package"
rm -rf "$root"
mkdir -p "$root/DEBIAN" "$root$app" "$root/usr/bin" "$root/usr/share/doc/$package" "$root/etc/apparmor.d" "$work/dist"

export PKG_CONFIG_PATH="$deps/lib/pkgconfig" GI_TYPELIB_PATH="$deps/lib/girepository-1.0" XDG_DATA_DIRS="$deps/share:/usr/local/share:/usr/share"
LD_LIBRARY_PATH="$deps/lib" LIBS="$deps/lib" PREFIX="$root$app" INSTALLED="$app" WORK="$work" "$here/build.sh" "${1:-release}"

# Debian has another version of this one, which Ubuntu's system libraries and
# ours were built with.
cp -L "/usr/lib/$(gcc -print-multiarch)/libjpeg.so.8" "$root$app/lib/"
# Only the libraries it loads.
used=$(ldd "$root$app/bin/spaceherd" | awk '{print $1}')
for f in "$root$app"/lib/*.so*; do
  name=$(objdump -p "$f" | awk '/SONAME/ {print $2}')
  grep -qxF "$name" <<< "$used" || rm "$f"
done
strip --strip-unneeded "$root$app/bin/spaceherd" "$root$app"/lib/*.so*

mv "$root$app/share/applications" "$root$app/share/icons" "$root/usr/share/"
mv "$root$app/share/doc/spaceherd/apparmor" "$root/etc/apparmor.d/$profile"
mv "$root$app"/share/doc/spaceherd/* "$root/usr/share/doc/$package/"
rm -r "$root$app/share/doc"
mv "$root/usr/share/doc/$package/LICENSE" "$root/usr/share/doc/$package/copyright"
cp -r "$deps/licenses" "$root/usr/share/doc/$package/"
mkdir "$root/usr/share/doc/$package/licenses/libjpeg-turbo"
cp /usr/share/doc/libjpeg-turbo8/copyright "$root/usr/share/doc/$package/licenses/libjpeg-turbo/"
ln -s "$app/bin/spaceherd" "$root/usr/bin/$package"
echo "/etc/apparmor.d/$profile" > "$root/DEBIAN/conffiles"

# The system's libraries it needs, with the versions 24.04 has.
stub=$(mktemp -d); trap 'rm -rf "$stub"' EXIT
mkdir "$stub/debian"; printf 'Source: x\n\nPackage: x\nArchitecture: any\n' > "$stub/debian/control"
needs=$(cd "$stub" && dpkg-shlibdeps -O --ignore-missing-info "-l$root$app/lib" "$root$app/bin/spaceherd" "$root$app"/lib/*.so* 2>/dev/null | sed -n 's/^shlibs:Depends=//p' | sed -E 's/libjpeg8[^,]*, //')
[ -n "$needs" ]
case $needs in *libjpeg*) echo "still needs Ubuntu's libjpeg" >&2; exit 1 ;; esac
cat > "$root/DEBIAN/control" <<C
Package: $package
Version: $version
Architecture: $arch
Maintainer: Sebastian Ruiz <me@sruiz.uk>
Installed-Size: $(du -sk "$root" | cut -f1)
Depends: $needs, bubblewrap, curl, libegl1, gsettings-desktop-schemas, adwaita-icon-theme
Recommends: pkexec
Section: devel
Priority: optional
Homepage: https://github.com/sebastian-ruiz/spaceherd
Description: herdr on the left, VS Code on the right, switching together
 With Ghostty's terminal and WebKitGTK.
C
cat > "$root/DEBIAN/postinst" <<P
#!/bin/sh
set -e
# The Electron app's package (up to 0.1.10) had the command as an alternative,
# and removes that after this one was unpacked.
if [ "\$1" = configure ]; then
  [ ! -e /var/lib/dpkg/alternatives/$package ] || update-alternatives --remove-all $package || true
  ln -sfn $app/bin/spaceherd /usr/bin/$package
fi
if [ "\$1" = configure ] && aa-enabled --quiet 2>/dev/null; then
  apparmor_parser -r -T -W /etc/apparmor.d/$profile || true
fi
P
cat > "$root/DEBIAN/prerm" <<P
#!/bin/sh
set -e
if [ "\$1" = remove ] && aa-enabled --quiet 2>/dev/null; then
  apparmor_parser -R /etc/apparmor.d/$profile || true
fi
P
chmod 755 "$root/DEBIAN/postinst" "$root/DEBIAN/prerm"
chmod -R u=rwX,go=rX "$root"
deb="$work/dist/$title-$version-linux-$arch.deb"
dpkg-deb --root-owner-group -Zxz --build "$root" "$deb"
dpkg-deb -I "$deb"; ls -l "$deb"
