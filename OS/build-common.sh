#!/bin/bash
# OnLiPosOS のビルドの共通の部分（build.sh と build-rpi.sh が読み込む。単体では動かさない）。
# Debian 13（trixie）の root の中で、mmdebstrap で OS の中身（$ROOTFS）を作るところまで。
#
# 呼ぶ側が先に決めておくもの:
#   HERE VERSION CLIENT_DEB WORK MIRROR（build.sh の頭を参照）
#   KIND   iso（USB 起動のお試し・インストーラー）か rpi（Raspberry Pi の SD に直接書くイメージ）
#   ARCH   amd64 か arm64
# 呼ぶ側が決めてもよい関数:
#   hook_before_initramfs   initramfs を作る直前（rpi は /boot/firmware を用意する）
#   hook_after_initramfs    initramfs を作った直後

step() { echo "::group::$*" 2>/dev/null || true; echo "== $*"; }
endstep() { echo "::endgroup::" 2>/dev/null || true; }

# 作るものに合わせたパッケージの一覧（packages*.txt）を、mmdebstrap の --include の形にする
package_list() {
  local files=("$HERE/packages.txt")
  case "$KIND-$ARCH" in
    iso-amd64) files+=("$HERE/packages-iso.txt" "$HERE/packages-pcfirmware.txt" "$HERE/packages-amd64.txt") ;;
    iso-arm64) files+=("$HERE/packages-iso.txt" "$HERE/packages-pcfirmware.txt" "$HERE/packages-arm64.txt") ;;
    rpi-arm64) files+=("$HERE/packages-rpi.txt") ;;
    *) echo "作れない組み合わせです: $KIND $ARCH" >&2; return 1 ;;
  esac
  cat "${files[@]}" | grep -v '^[[:space:]]*#' | xargs | tr ' ' ','
}

# $ROOTFS（$WORK/rootfs）に OS の中身を作る。作り終えたら、bind マウントも外してある
build_rootfs() {
ROOTFS="$WORK/rootfs"
rm -rf "$WORK"
mkdir -p "$WORK"

step "Debian の最小構成を作る"
packages=$(package_list)
mmdebstrap --mode=root --variant=minbase \
  --components="main contrib non-free non-free-firmware" \
  --include="$packages" \
  --aptopt='APT::Install-Recommends "false"' \
  --dpkgopt='path-exclude=/usr/share/doc/*' --dpkgopt='path-include=/usr/share/doc/*/copyright' \
  --dpkgopt='path-exclude=/usr/share/man/*' \
  trixie "$ROOTFS" \
  "deb $MIRROR trixie main contrib non-free non-free-firmware" \
  "deb $MIRROR trixie-updates main contrib non-free non-free-firmware" \
  "deb http://security.debian.org/debian-security trixie-security main contrib non-free non-free-firmware"
endstep

in_root() { chroot "$ROOTFS" /usr/bin/env LANG=C.UTF-8 DEBIAN_FRONTEND=noninteractive "$@"; }
for d in dev dev/pts proc sys; do mount --bind "/$d" "$ROOTFS/$d"; done
cleanup() { for d in sys proc dev/pts dev; do umount -l "$ROOTFS/$d" 2>/dev/null || true; done; }
trap cleanup EXIT

step "OnLiPos Client を入れる"
cp "$CLIENT_DEB" "$ROOTFS/tmp/onlipos-client.deb"
in_root apt-get install -y -q /tmp/onlipos-client.deb
rm "$ROOTFS/tmp/onlipos-client.deb"
# 足りないライブラリがあれば、ここで止める
# （libdartjni.so は Android 用で、Linux では読み込まれない）
if in_root sh -c 'export LD_LIBRARY_PATH=/opt/onlipos/lib; for f in /opt/onlipos/onlipos /opt/onlipos/lib/*.so; do case "$f" in */libdartjni.so) continue ;; esac; ldd "$f"; done' | grep 'not found'; then
  echo "OnLiPos Client に必要なライブラリが足りません" >&2; exit 1
fi
endstep

step "OnLiPosOS の設定を入れる"
# 持ち主は root にする（sudo・polkit は root 以外が持つ設定ファイルを読まない）
cp -r --preserve=mode,timestamps "$HERE/rootfs/." "$ROOTFS/"
if [ "$KIND" = rpi ]; then
  # SD に直接書くイメージには、USB 起動の印とインストーラーの権限は要らない（インストール済みと同じ動きにする）
  rm -f "$ROOTFS/etc/onliposos/live" "$ROOTFS/etc/sudoers.d/onliposos-live"
fi
chmod 0440 "$ROOTFS"/etc/sudoers.d/onliposos-*
chmod 0755 "$ROOTFS/usr/sbin/onliposos-os-update"
# OS の更新の署名を確かめる公開鍵（OS/update/update-public-key.txt は Ed25519 の生の 32 バイトを base64 にしたもの）。
# 空のときは空のファイルを置き、onliposos-os-update は更新を断る
pub=$(tr -d '[:space:]' <"$HERE/update/update-public-key.txt")
mkdir -p "$ROOTFS/usr/share/onliposos"
if [ -n "$pub" ]; then
  { printf '\x30\x2a\x30\x05\x06\x03\x2b\x65\x70\x03\x21\x00'; printf '%s' "$pub" | base64 -d; } \
    | openssl pkey -pubin -inform DER -out "$ROOTFS/usr/share/onliposos/update-key.pem"
else
  : >"$ROOTFS/usr/share/onliposos/update-key.pem"
fi
chmod 0644 "$ROOTFS/usr/share/onliposos/update-key.pem"
in_root visudo -cq
cat >"$ROOTFS/etc/onliposos-release" <<EOF
NAME="OnLiPosOS"
VERSION="$VERSION"
ID=onliposos
ID_LIKE=debian
HOME_URL="https://github.com/Sqald/OnLiPos"
EOF
# 起動ロゴ: 読み込み中の表示・パスワード入力の部品は Debian の spinner テーマから借りる
for f in "$ROOTFS"/usr/share/plymouth/themes/spinner/*.png; do
  name=$(basename "$f")
  case "$name" in watermark.png|background*.png) continue ;; esac
  cp -n "$f" "$ROOTFS/usr/share/plymouth/themes/onliposos/$name"
done

in_root useradd --create-home --shell /usr/sbin/nologin --groups video,render,input,audio pos
install -d -o 1000 -g 1000 -m 0700 "$ROOTFS/var/lib/onliposos/client"
echo "ja_JP.UTF-8 UTF-8" >"$ROOTFS/etc/locale.gen"
in_root locale-gen
echo 'LANG=ja_JP.UTF-8' >"$ROOTFS/etc/default/locale"
ln -sf /usr/share/zoneinfo/Asia/Tokyo "$ROOTFS/etc/localtime"
echo Asia/Tokyo >"$ROOTFS/etc/timezone"
cat >"$ROOTFS/etc/default/keyboard" <<EOF
XKBMODEL="jp106"
XKBLAYOUT="jp"
XKBVARIANT=""
XKBOPTIONS=""
EOF
if [ "$KIND" = rpi ]; then
  in_root systemctl enable onliposos-kiosk.service onliposos-firstboot.service onliposos-provision.service onliposos-growroot.service onliposos-os-update-guard.service NetworkManager.service nftables.service systemd-timesyncd.service
else
  in_root systemctl enable onliposos-kiosk.service onliposos-firstboot.service onliposos-provision.service onliposos-debug-log.service onliposos-debug-kmsg.service onliposos-persist-setup.service onliposos-os-update-guard.service NetworkManager.service nftables.service systemd-timesyncd.service
fi
in_root systemctl set-default graphical.target
in_root systemctl mask getty@tty1.service autovt@.service
in_root plymouth-set-default-theme onliposos
# 起動中の画面で日本語を出すフォント（使う文字だけ。initramfs に入れる）
mkdir -p "$ROOTFS/usr/share/onliposos"
python3 "$HERE/artwork/make-boot-font.py" \
  "$ROOTFS/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc" "$ROOTFS/usr/share/onliposos/boot-font.otf" \
  "$HERE"/rootfs/usr/lib/onliposos/* "$HERE"/rootfs/etc/initramfs-tools/scripts/*/* "$HERE/rootfs/usr/share/plymouth/themes/onliposos/onliposos.plymouth"
if declare -F hook_before_initramfs >/dev/null; then hook_before_initramfs; fi
in_root update-initramfs -u -k all
if declare -F hook_after_initramfs >/dev/null; then hook_after_initramfs; fi
endstep

step "片付け"
in_root apt-get clean
rm -rf "$ROOTFS"/var/lib/apt/lists/* "$ROOTFS"/var/cache/apt/*.bin "$ROOTFS"/tmp/* "$ROOTFS"/var/log/*.log
: >"$ROOTFS/etc/machine-id"
rm -f "$ROOTFS/var/lib/dbus/machine-id"
cleanup
trap - EXIT
endstep
}
