#!/bin/bash
# OnLiPosOS の ISO（USB メモリに書ける、お試し起動とインストールを兼ねたイメージ）を作る。
#
#   docker run --rm --privileged -v "$PWD:/src" debian:trixie \
#     bash /src/OS/build.sh --client-deb /src/dist/onlipos-client.deb --out /src/out
#
# Debian 13（trixie）の root で動かす（mmdebstrap で中身を作り、xorriso で ISO にする）。
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
VERSION=$(cat "$HERE/VERSION")
CLIENT_DEB=""
OUT="$HERE/out"
WORK=/tmp/onliposos-build
MIRROR=http://deb.debian.org/debian

while [ $# -gt 0 ]; do
  case "$1" in
    --client-deb) CLIENT_DEB=$(realpath "$2"); shift 2 ;;
    --out) OUT="$2"; shift 2 ;;
    --work) WORK="$2"; shift 2 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done
[ -f "$CLIENT_DEB" ] || { echo "--client-deb で OnLiPos Client の .deb を指定してください" >&2; exit 2; }

step() { echo "::group::$*" 2>/dev/null || true; echo "== $*"; }
endstep() { echo "::endgroup::" 2>/dev/null || true; }

# 配るもののソースコードの入手先（GPL などの条件）: 入っているパッケージと版の一覧と説明を ISO と一緒に置く
write_manifest() {
  local q='${binary:Package}\t${Version}\t${source:Package}\t${source:Version}\n'
  {
    printf '# OnLiPosOS %s に入っている Debian のパッケージ\n' "$VERSION"
    printf '# パッケージ\t版\tソースパッケージ\tソースの版\n'
    dpkg-query --admindir="$ROOTFS/var/lib/dpkg" -W -f="$q" | sort
    printf '# ISO の起動部分（BIOS 用 GRUB と UEFI 用 shim / GRUB）に使ったビルド環境のパッケージ\n'
    dpkg-query -W -f="$q" grub-pc-bin grub-efi-amd64-signed shim-signed shim-helpers-amd64-signed | sort
  } >"$ISO/packages.txt"
  sed "s/@VERSION@/$VERSION/" "$HERE/SOURCES.txt" >"$ISO/SOURCES.txt"
  cp "$ISO/packages.txt" "$OUT/onliposos-$VERSION-amd64.packages.txt"
  cp "$ISO/SOURCES.txt" "$OUT/onliposos-$VERSION-amd64.SOURCES.txt"
}

step "ビルドに使う道具を入れる"
export DEBIAN_FRONTEND=noninteractive
apt-get update -q
apt-get install -y -q --no-install-recommends \
  mmdebstrap ca-certificates squashfs-tools xorriso mtools dosfstools \
  grub-common grub-pc-bin grub-efi-amd64-bin grub-efi-amd64-signed shim-signed shim-helpers-amd64-signed \
  fonts-dejavu-core python3-fonttools openssl
endstep

ROOTFS="$WORK/rootfs"
ISO="$WORK/iso"
rm -rf "$WORK"
mkdir -p "$WORK" "$ISO" "$OUT"

step "Debian の最小構成を作る"
packages=$(grep -v '^\s*#' "$HERE/packages.txt" | xargs | tr ' ' ',')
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
chmod 0440 "$ROOTFS/etc/sudoers.d/onliposos-live" "$ROOTFS/etc/sudoers.d/onliposos-os-update"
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
in_root systemctl enable onliposos-kiosk.service onliposos-firstboot.service onliposos-debug-log.service onliposos-debug-kmsg.service onliposos-persist-setup.service onliposos-os-update-guard.service NetworkManager.service nftables.service systemd-timesyncd.service
in_root systemctl set-default graphical.target
in_root systemctl mask getty@tty1.service autovt@.service
in_root plymouth-set-default-theme onliposos
# 起動中の画面で日本語を出すフォント（使う文字だけ。initramfs に入れる）
mkdir -p "$ROOTFS/usr/share/onliposos"
python3 "$HERE/artwork/make-boot-font.py" \
  "$ROOTFS/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc" "$ROOTFS/usr/share/onliposos/boot-font.otf" \
  "$HERE"/rootfs/usr/lib/onliposos/* "$HERE"/rootfs/etc/initramfs-tools/scripts/*/* "$HERE/rootfs/usr/share/plymouth/themes/onliposos/onliposos.plymouth"
in_root update-initramfs -u -k all
endstep

step "片付け"
in_root apt-get clean
rm -rf "$ROOTFS"/var/lib/apt/lists/* "$ROOTFS"/var/cache/apt/*.bin "$ROOTFS"/tmp/* "$ROOTFS"/var/log/*.log
: >"$ROOTFS/etc/machine-id"
rm -f "$ROOTFS/var/lib/dbus/machine-id"
cleanup
trap - EXIT
endstep

step "ISO の中身を作る"
mkdir -p "$ISO/live" "$ISO/.disk" "$ISO/boot/grub/fonts" "$ISO/boot/grub/i386-pc"
cp -r "$HERE/iso/." "$ISO/"
cp "$(ls "$ROOTFS"/boot/vmlinuz-* | sort -V | tail -n1)" "$ISO/live/vmlinuz"
cp "$(ls "$ROOTFS"/boot/initrd.img-* | sort -V | tail -n1)" "$ISO/live/initrd.img"
mksquashfs "$ROOTFS" "$ISO/live/filesystem.squashfs" -comp zstd -Xcompression-level 15 -noappend -quiet
touch "$ISO/.disk/onliposos"
echo "OnLiPosOS $VERSION amd64 $(date -u +%Y%m%d)" >"$ISO/.disk/info"
write_manifest
grub-mkfont -s 22 -o "$ISO/boot/grub/fonts/menu.pf2" /usr/share/fonts/truetype/dejavu/DejaVuSans.ttf
grub-mkfont -s 16 -o "$ISO/boot/grub/fonts/small.pf2" /usr/share/fonts/truetype/dejavu/DejaVuSans.ttf

# BIOS: CD/USB どちらから起動しても /boot/grub/grub.cfg を読む
cp /usr/lib/grub/i386-pc/*.mod /usr/lib/grub/i386-pc/*.lst "$ISO/boot/grub/i386-pc/"
grub-mkimage -O i386-pc-eltorito -p /boot/grub -o "$ISO/boot/grub/i386-pc/eltorito.img" \
  biosdisk iso9660 part_msdos part_gpt search search_fs_file configfile normal linux echo test \
  all_video gfxterm gfxmenu png font

# UEFI: Secure Boot のまま起動できるよう、Debian の署名つき shim と GRUB を使う
EFI_IMG="$WORK/efi.img"
# 調べるための起動で記録を書き出せるよう、少し余裕を持たせる
mkfs.vfat -n ONLIPOS-LOG -C "$EFI_IMG" 32768 >/dev/null
mmd -i "$EFI_IMG" ::/EFI ::/EFI/BOOT
mcopy -i "$EFI_IMG" /usr/lib/shim/shimx64.efi.signed ::/EFI/BOOT/BOOTX64.EFI
mcopy -i "$EFI_IMG" /usr/lib/shim/mmx64.efi.signed ::/EFI/BOOT/mmx64.efi
mcopy -i "$EFI_IMG" /usr/lib/grub/x86_64-efi-signed/gcdx64.efi.signed ::/EFI/BOOT/grubx64.efi
endstep

step "ISO を作る"
NAME="onliposos-$VERSION-amd64.iso"
xorriso -as mkisofs \
  -r -J -joliet-long -iso-level 3 -V ONLIPOSOS \
  -o "$OUT/$NAME" \
  --grub2-mbr /usr/lib/grub/i386-pc/boot_hybrid.img \
  -partition_offset 16 \
  --mbr-force-bootable \
  -append_partition 2 28732ac11ff8d211ba4b00a0c93ec93b "$EFI_IMG" \
  -appended_part_as_gpt \
  -iso_mbr_part_type a2a0d0ebe5b9334487c068b6b72699c7 \
  -c boot/grub/boot.cat \
  -b boot/grub/i386-pc/eltorito.img -no-emul-boot -boot-load-size 4 -boot-info-table --grub2-boot-info \
  -eltorito-alt-boot -e '--interval:appended_partition_2:::' -no-emul-boot \
  "$ISO"
(cd "$OUT" && sha256sum "$NAME" >"$NAME.sha256")
ls -lh "$OUT"
endstep
