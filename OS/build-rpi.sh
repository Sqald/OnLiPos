#!/bin/bash
# OnLiPosOS の Raspberry Pi 用イメージ（SD カードに直接書くイメージ）を作る。
#
#   docker run --rm --privileged -v "$PWD:/src" debian:trixie \
#     bash /src/OS/build-rpi.sh --client-deb /src/dist/onlipos-client_arm64.deb --out /src/out
#
# arm64 の機械（GitHub の ubuntu-24.04-arm など）の Debian 13（trixie）の root で動かす。
# できるもの: onliposos-<版>-raspberrypi-arm64.img.xz（Raspberry Pi Imager・balenaEtcher などで SD に書く）
#
# ISO（build.sh）との違い
#   - USB 起動のお試し・インストーラーはない。SD カードに書いたイメージがそのまま、インストール済みの OnLiPosOS として動く
#   - 起動は Raspberry Pi のファームウェア（Debian の raspi-firmware）→ カーネル。GRUB・UEFI は使わない
#   - パーティションは MBR: 1 = FAT32（ONLIPOS-FW、/boot/firmware、ファームウェア・カーネル・initramfs）/ 2 = ext4（onliposos-root、/）
#     2 は小さく作り、初回の起動で SD いっぱいまで広げる（growroot）
#   - TPM がないので、ディスクは暗号化しない。端末の秘密の情報はこの SD に固有の鍵で暗号化して持つ（firstboot）
#   - 端末のデータ（/var/lib/onliposos）は、ルートと同じ領域に置く
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
VERSION=$(cat "$HERE/VERSION")
CLIENT_DEB=""
OUT="$HERE/out"
ARCH=arm64
KIND=rpi
WORK=/tmp/onliposos-build
MIRROR=http://deb.debian.org/debian
FW_MB=512

while [ $# -gt 0 ]; do
  case "$1" in
    --client-deb) CLIENT_DEB=$(realpath "$2"); shift 2 ;;
    --out) OUT="$2"; shift 2 ;;
    --work) WORK="$2"; shift 2 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done
[ "$(dpkg --print-architecture)" = arm64 ] || { echo "Raspberry Pi 用のイメージは arm64 の機械で作ってください" >&2; exit 2; }
[ -f "$CLIENT_DEB" ] || { echo "--client-deb で OnLiPos Client（arm64）の .deb を指定してください" >&2; exit 2; }

. "$HERE/build-common.sh"
NAME="onliposos-$VERSION-raspberrypi-arm64"

# initramfs を作る直前: 起動の設定と fstab を置く（raspi-firmware が、initramfs を作るたびに
# /boot/firmware へカーネル・initramfs・DTB・config.txt・cmdline.txt を置き直す）
hook_before_initramfs() {
  rm -f "$ROOTFS/etc/onliposos/live"
  cat >"$ROOTFS/etc/fstab" <<FSTAB
# OnLiPosOS（Raspberry Pi）
LABEL=onliposos-root  /               ext4  defaults,noatime  0 1
LABEL=ONLIPOS-FW      /boot/firmware  vfat  umask=0077,nofail  0 2
FSTAB
  # 領域の名前で探す（SD でも USB のディスクでも起動できる）。Raspberry Pi 4 は CMA を指定しない
  cat >"$ROOTFS/etc/default/raspi-firmware" <<DEFAULT
ROOTPART="LABEL=onliposos-root"
CMA=0
DEFAULT
  echo 'quiet splash loglevel=3 vt.global_cursor_default=0 fsck.repair=yes' >"$ROOTFS/etc/default/raspi-extra-cmdline"
  # config.txt に足す設定（Raspberry Pi のファームウェアの起動ロゴと、起動の文字を出さない）
  cat >"$ROOTFS/etc/default/raspi-firmware-custom" <<CUSTOM
disable_splash=1
boot_delay=0
CUSTOM
  # 初回の起動でルートの領域を広げる（growroot）
  mkdir -p "$ROOTFS/etc/onliposos"
  : >"$ROOTFS/etc/onliposos/growroot"
  mkdir -p "$ROOTFS/boot/firmware"
}

step "ビルドに使う道具を入れる"
export DEBIAN_FRONTEND=noninteractive
apt-get update -q
apt-get install -y -q --no-install-recommends \
  mmdebstrap ca-certificates e2fsprogs mtools dosfstools fdisk xz-utils \
  fonts-dejavu-core python3-fonttools openssl
endstep

mkdir -p "$OUT"
build_rootfs

step "イメージを組み立てる"
# ファームウェア・カーネル・initramfs（FAT の領域に入れるもの）を取り出す。ルートの /boot/firmware は空にする
FW="$WORK/firmware"
mkdir -p "$FW"
cp -a "$ROOTFS/boot/firmware/." "$FW/"
rm -rf "${ROOTFS:?}/boot/firmware"/*
for f in config.txt cmdline.txt start4.elf fixup4.dat; do
  [ -f "$FW/$f" ] || { echo "/boot/firmware に $f がありません（raspi-firmware の設定を確認してください）" >&2; exit 1; }
done
ls "$FW"/vmlinuz-* "$FW"/initrd.img-* >/dev/null
ls "$FW"/bcm2711-rpi-4-b.dtb "$FW"/bcm2712-rpi-5-b.dtb >/dev/null
# 起動の文字から、ルートの領域の名前を確かめる
grep -q 'root=LABEL=onliposos-root' "$FW/cmdline.txt" || { echo "cmdline.txt のルートの指定が違います: $(cat "$FW/cmdline.txt")" >&2; exit 1; }
# 起動の記録（誰がどの版か）はルートの中に残る。ここでは版だけ FAT にも置く
echo "OnLiPosOS $VERSION arm64 $(date -u +%Y%m%d)" >"$FW/onliposos-version.txt"

# 入っているパッケージと版（ソースコードの入手先の一覧）
q='${binary:Package}\t${Version}\t${source:Package}\t${source:Version}\n'
{
  printf '# OnLiPosOS %s (Raspberry Pi, arm64) に入っている Debian のパッケージ\n' "$VERSION"
  printf '# パッケージ\t版\tソースパッケージ\tソースの版\n'
  dpkg-query --admindir="$ROOTFS/var/lib/dpkg" -W -f="$q" | sort
} >"$OUT/$NAME.packages.txt"
sed "s/@VERSION@/$VERSION/" "$HERE/SOURCES.txt" >"$OUT/$NAME.SOURCES.txt"

# ルート（ext4）: 中身の大きさに余裕を足す。初回の起動で SD いっぱいまで広げる
used_mb=$(du -sm --apparent-size "$ROOTFS" | cut -f1)
root_mb=$(( used_mb * 115 / 100 + 400 ))
ROOT_IMG="$WORK/root.img"
rm -f "$ROOT_IMG"
truncate -s "${root_mb}M" "$ROOT_IMG"
mke2fs -q -t ext4 -m 1 -L onliposos-root -E root_owner=0:0 -d "$ROOTFS" "$ROOT_IMG"
e2fsck -fn "$ROOT_IMG" >/dev/null

# ファームウェア（FAT32）
FW_IMG="$WORK/firmware.img"
rm -f "$FW_IMG"
truncate -s "${FW_MB}M" "$FW_IMG"
mkfs.vfat -F 32 -n ONLIPOS-FW "$FW_IMG" >/dev/null
mcopy -s -p -Q -i "$FW_IMG" "$FW"/* ::/

# 全体（MBR）: 1MiB の空き → FAT → ext4
IMG="$WORK/$NAME.img"
fw_start=2048
fw_sectors=$(( FW_MB * 2048 ))
root_start=$(( fw_start + fw_sectors ))
root_sectors=$(( root_mb * 2048 ))
rm -f "$IMG"
truncate -s "$(( (root_start + root_sectors + 2048) * 512 ))" "$IMG"
sfdisk --quiet "$IMG" <<TABLE
label: dos
label-id: 0x4f6e4c50
unit: sectors

start=$fw_start, size=$fw_sectors, type=c, bootable
start=$root_start, size=$root_sectors, type=83
TABLE
dd if="$FW_IMG" of="$IMG" bs=512 seek="$fw_start" conv=notrunc status=none
dd if="$ROOT_IMG" of="$IMG" bs=512 seek="$root_start" conv=notrunc status=none
rm -f "$FW_IMG" "$ROOT_IMG"
endstep

step "圧縮する"
xz -T0 -6 -c "$IMG" >"$OUT/$NAME.img.xz"
(cd "$OUT" && sha256sum "$NAME.img.xz" >"$NAME.img.xz.sha256")
ls -lh "$OUT"
endstep
