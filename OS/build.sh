#!/bin/bash
# OnLiPosOS の ISO（USB メモリに書ける、お試し起動とインストールを兼ねたイメージ）を作る。
#
#   docker run --rm --privileged -v "$PWD:/src" debian:trixie \
#     bash /src/OS/build.sh --client-deb /src/dist/onlipos-client.deb --out /src/out [--arch amd64|arm64]
#
# --arch は、動かしている Debian と同じ CPU を指定する（既定は amd64。arm64 は UEFI のみ）。
# arm64 は arm64 の機械（GitHub の ubuntu-24.04-arm など）の docker で動かす。
# Raspberry Pi の SD に直接書くイメージは build-rpi.sh。
#
# Debian 13（trixie）の root で動かす（mmdebstrap で中身を作り、xorriso で ISO にする）。
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
VERSION=$(cat "$HERE/VERSION")
CLIENT_DEB=""
OUT="$HERE/out"
ARCH=amd64
KIND=iso
WORK=/tmp/onliposos-build
MIRROR=http://deb.debian.org/debian

while [ $# -gt 0 ]; do
  case "$1" in
    --client-deb) CLIENT_DEB=$(realpath "$2"); shift 2 ;;
    --out) OUT="$2"; shift 2 ;;
    --work) WORK="$2"; shift 2 ;;
    --arch) ARCH="$2"; shift 2 ;;
    *) echo "unknown option: $1" >&2; exit 2 ;;
  esac
done
case "$ARCH" in amd64 | arm64) ;; *) echo "--arch は amd64 か arm64 です" >&2; exit 2 ;; esac
[ "$(dpkg --print-architecture)" = "$ARCH" ] || { echo "このビルドは $(dpkg --print-architecture) の機械です。--arch $ARCH は同じ CPU の機械で動かしてください" >&2; exit 2; }
[ -f "$CLIENT_DEB" ] || { echo "--client-deb で OnLiPos Client の .deb を指定してください" >&2; exit 2; }

. "$HERE/build-common.sh"

# 配るもののソースコードの入手先（GPL などの条件）: 入っているパッケージと版の一覧と説明を ISO と一緒に置く
write_manifest() {
  local q='${binary:Package}\t${Version}\t${source:Package}\t${source:Version}\n'
  local bootpkgs
  case "$ARCH" in
    amd64) bootpkgs="grub-pc-bin grub-efi-amd64-signed shim-signed shim-helpers-amd64-signed" ;;
    arm64) bootpkgs="grub-efi-arm64-bin grub-efi-arm64-signed shim-signed shim-helpers-arm64-signed" ;;
  esac
  {
    printf '# OnLiPosOS %s (%s) に入っている Debian のパッケージ\n' "$VERSION" "$ARCH"
    printf '# パッケージ\t版\tソースパッケージ\tソースの版\n'
    dpkg-query --admindir="$ROOTFS/var/lib/dpkg" -W -f="$q" | sort
    printf '# ISO の起動部分（UEFI 用 shim / GRUB と、amd64 は BIOS 用 GRUB）に使ったビルド環境のパッケージ\n'
    # shellcheck disable=SC2086
    dpkg-query -W -f="$q" $bootpkgs | sort
  } >"$ISO/packages.txt"
  sed "s/@VERSION@/$VERSION/" "$HERE/SOURCES.txt" >"$ISO/SOURCES.txt"
  cp "$ISO/packages.txt" "$OUT/onliposos-$VERSION-$ARCH.packages.txt"
  cp "$ISO/SOURCES.txt" "$OUT/onliposos-$VERSION-$ARCH.SOURCES.txt"
}

step "ビルドに使う道具を入れる"
export DEBIAN_FRONTEND=noninteractive
apt-get update -q
case "$ARCH" in
  amd64) boot_tools="grub-pc-bin grub-efi-amd64-bin grub-efi-amd64-signed shim-signed shim-helpers-amd64-signed" ;;
  arm64) boot_tools="grub-efi-arm64-bin grub-efi-arm64-signed shim-signed shim-helpers-arm64-signed" ;;
esac
# shellcheck disable=SC2086
apt-get install -y -q --no-install-recommends \
  mmdebstrap ca-certificates squashfs-tools xorriso mtools dosfstools \
  grub-common $boot_tools \
  fonts-dejavu-core python3-fonttools openssl
endstep

ISO="$WORK/iso"
mkdir -p "$OUT"
build_rootfs
mkdir -p "$ISO"

step "ISO の中身を作る"
mkdir -p "$ISO/live" "$ISO/.disk" "$ISO/boot/grub/fonts"
cp -r "$HERE/iso/." "$ISO/"
cp "$(ls "$ROOTFS"/boot/vmlinuz-* | sort -V | tail -n1)" "$ISO/live/vmlinuz"
cp "$(ls "$ROOTFS"/boot/initrd.img-* | sort -V | tail -n1)" "$ISO/live/initrd.img"
mksquashfs "$ROOTFS" "$ISO/live/filesystem.squashfs" -comp zstd -Xcompression-level 15 -noappend -quiet
touch "$ISO/.disk/onliposos"
echo "OnLiPosOS $VERSION $ARCH $(date -u +%Y%m%d)" >"$ISO/.disk/info"
write_manifest
grub-mkfont -s 22 -o "$ISO/boot/grub/fonts/menu.pf2" /usr/share/fonts/truetype/dejavu/DejaVuSans.ttf
grub-mkfont -s 16 -o "$ISO/boot/grub/fonts/small.pf2" /usr/share/fonts/truetype/dejavu/DejaVuSans.ttf

if [ "$ARCH" = amd64 ]; then
  mkdir -p "$ISO/boot/grub/i386-pc"
  # BIOS: CD/USB どちらから起動しても /boot/grub/grub.cfg を読む
  cp /usr/lib/grub/i386-pc/*.mod /usr/lib/grub/i386-pc/*.lst "$ISO/boot/grub/i386-pc/"
  grub-mkimage -O i386-pc-eltorito -p /boot/grub -o "$ISO/boot/grub/i386-pc/eltorito.img" \
    biosdisk iso9660 part_msdos part_gpt search search_fs_file configfile normal linux echo test \
    all_video gfxterm gfxmenu png font
fi

# 領域の種類（GPT）: 1 = ISO 本体は「Linux のファイルシステム」（Windows はドライブにしない。
# 「Microsoft basic data」だと Windows が読めない領域として出し、フォーマットを勧めてしまう）、2 = EFI（Windows は出さない）、
# 3 = ONLIPOS-CFG は「Microsoft basic data」（Windows・Mac でドライブとして開ける）

# UEFI: Secure Boot のまま起動できるよう、Debian の署名つき shim と GRUB を使う
EFI_IMG="$WORK/efi.img"
# 調べるための起動で記録を書き出せるよう、少し余裕を持たせる
mkfs.vfat -n ONLIPOS-LOG -C "$EFI_IMG" 32768 >/dev/null
mmd -i "$EFI_IMG" ::/EFI ::/EFI/BOOT
if [ "$ARCH" = amd64 ]; then
  mcopy -i "$EFI_IMG" /usr/lib/shim/shimx64.efi.signed ::/EFI/BOOT/BOOTX64.EFI
  mcopy -i "$EFI_IMG" /usr/lib/shim/mmx64.efi.signed ::/EFI/BOOT/mmx64.efi
  mcopy -i "$EFI_IMG" /usr/lib/grub/x86_64-efi-signed/gcdx64.efi.signed ::/EFI/BOOT/grubx64.efi
else
  mcopy -i "$EFI_IMG" /usr/lib/shim/shimaa64.efi.signed ::/EFI/BOOT/BOOTAA64.EFI
  # MokManager は arm64 の shim-signed に入っていないことがある（あれば入れる）
  [ ! -f /usr/lib/shim/mmaa64.efi.signed ] || mcopy -i "$EFI_IMG" /usr/lib/shim/mmaa64.efi.signed ::/EFI/BOOT/mmaa64.efi
  mcopy -i "$EFI_IMG" /usr/lib/grub/arm64-efi-signed/gcdaa64.efi.signed ::/EFI/BOOT/grubaa64.efi
fi

# ゼロタッチ設定ファイル（onlipos-provision.json）を置く領域。USB メモリに書くと Windows・Mac・Linux のどれでも
# 「ONLIPOS-CFG」というドライブとして開ける（FAT）。中身は起動時に onliposos-provision が読む
CFG_IMG="$WORK/cfg.img"
mkfs.vfat -n ONLIPOS-CFG -C "$CFG_IMG" 16384 >/dev/null
sed 's/$/\r/' "$HERE/cfg/README.txt" >"$WORK/README.txt"
mcopy -i "$CFG_IMG" "$WORK/README.txt" ::/README.txt
endstep

step "ISO を作る"
NAME="onliposos-$VERSION-$ARCH.iso"
if [ "$ARCH" = amd64 ]; then
  xorriso -as mkisofs \
    -r -J -joliet-long -iso-level 3 -V ONLIPOSOS \
    -o "$OUT/$NAME" \
    --grub2-mbr /usr/lib/grub/i386-pc/boot_hybrid.img \
    -partition_offset 16 \
    --mbr-force-bootable \
    -append_partition 2 28732ac11ff8d211ba4b00a0c93ec93b "$EFI_IMG" \
    -appended_part_as_gpt \
    -append_partition 3 a2a0d0ebe5b9334487c068b6b72699c7 "$CFG_IMG" \
    -iso_mbr_part_type af3dc60f838472478e793d69d8477de4 \
    -c boot/grub/boot.cat \
    -b boot/grub/i386-pc/eltorito.img -no-emul-boot -boot-load-size 4 -boot-info-table --grub2-boot-info \
    -eltorito-alt-boot -e '--interval:appended_partition_2:::' -no-emul-boot \
    "$ISO"
else
  # arm64 は UEFI だけ（BIOS の起動の仕組みはない）。USB に書いたときも UEFI が EFI の領域を見つける。
  # -partition_offset 16: ISO を領域の表の中の 1 つの領域にする。表がないと、USB メモリ全体が ISO として
  # 使用中になり、あとから作る保存用の領域（save to USB）が「使用中」で初期化できない
  xorriso -as mkisofs \
    -r -J -joliet-long -iso-level 3 -V ONLIPOSOS \
    -o "$OUT/$NAME" \
    -partition_offset 16 \
    -append_partition 2 28732ac11ff8d211ba4b00a0c93ec93b "$EFI_IMG" \
    -appended_part_as_gpt \
    -append_partition 3 a2a0d0ebe5b9334487c068b6b72699c7 "$CFG_IMG" \
    -iso_mbr_part_type af3dc60f838472478e793d69d8477de4 \
    -c boot/grub/boot.cat \
    -e '--interval:appended_partition_2:::' -no-emul-boot \
    "$ISO"
fi
(cd "$OUT" && sha256sum "$NAME" >"$NAME.sha256")
ls -lh "$OUT"
endstep
