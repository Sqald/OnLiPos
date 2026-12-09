#!/bin/bash
# OnLiPos Client の Linux 版（flutter build linux の bundle）を .deb にする。
#   OS/client-deb/build-deb.sh <bundle のディレクトリ> <版> <出力する .deb> [amd64|arm64]
# /opt/onlipos に入り、/usr/bin/onlipos で起動する。
set -euo pipefail
bundle=$1 version=$2 out=$3 arch=${4:-amd64}
case "$arch" in amd64 | arm64) ;; *) echo "CPU は amd64 か arm64 です: $arch" >&2; exit 2 ;; esac
pkg=$(mktemp -d)
trap 'rm -rf "$pkg"' EXIT

mkdir -p "$pkg/DEBIAN" "$pkg/opt/onlipos" "$pkg/usr/bin" "$pkg/usr/share/applications" "$pkg/usr/share/pixmaps" "$pkg/usr/share/doc/onlipos-client"
cp -a "$bundle/." "$pkg/opt/onlipos/"
# Client だけの更新で入れた版との比べ方に使う（版の「+ビルド番号」は付けない）
echo "${version%%+*}" >"$pkg/opt/onlipos/VERSION"
ln -s /opt/onlipos/onlipos "$pkg/usr/bin/onlipos"
here=$(cd "$(dirname "$0")" && pwd)
cp "$here/../../Client/onlipos/assets/icon/icon.png" "$pkg/usr/share/pixmaps/onlipos.png"
cp "$here/copyright" "$pkg/usr/share/doc/onlipos-client/copyright"
cat >"$pkg/usr/share/applications/onlipos.desktop" <<DESKTOP
[Desktop Entry]
Type=Application
Name=OnLiPos
Comment=OnLiPos クラウドPOSレジ
Exec=/usr/bin/onlipos
Icon=onlipos
Categories=Office;
DESKTOP
cat >"$pkg/DEBIAN/control" <<CONTROL
Package: onlipos-client
Version: $version
Architecture: $arch
Maintainer: OnLiPos <noreply@onlipos.invalid>
Depends: libgtk-3-0t64 | libgtk-3-0, libsecret-1-0, libsqlite3-0, libstdc++6, libx11-6, libxi6
Section: misc
Priority: optional
Homepage: https://github.com/Sqald/OnLiPos
Description: OnLiPos cloud POS client
 OnLiPos Client for Linux (kiosk terminal for OnLiPos cloud POS).
CONTROL
dpkg-deb --root-owner-group --build "$pkg" "$out"
