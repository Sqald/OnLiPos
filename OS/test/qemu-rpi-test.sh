#!/bin/bash
# OnLiPosOS の Raspberry Pi 用イメージ（SD に直接書くイメージ）を確かめる。
#   OS/test/qemu-rpi-test.sh <onliposos-*-raspberrypi-arm64.img.xz か .img> <画面の保存先>
#
# 実機の Raspberry Pi の代わりに、QEMU の virt（arm64）で試す。Raspberry Pi 固有の起動（ファームウェア）は
# QEMU にないので、そこは中身の検査だけにして、そのあとの OS（initramfs → ルート → Client）を動かす。
#  1. 検査   : パーティションの表（MBR: FAT + ext4）、FAT の中身（config.txt・cmdline.txt・カーネル・initramfs・DTB・ファームウェア）
#  2. 起動   : FAT のカーネルと initramfs を取り出して、イメージを仮想ディスクにして起動する
#              （SD より 2GB 大きく見せ、初回の起動でルートの領域が広がるか）→ Client（明るい画面）
#  3. 再起動 : もう一度起動して、広げ直さず（印が消えている）Client まで進むか
#
# 必要なもの: qemu-system-arm, qemu-efi-aarch64 は不要, socat, mtools, fdisk, xz-utils, python3-pil
set -euo pipefail
img_in=$(realpath "$1")
out=$(realpath -m "$2")
mkdir -p "$out"
work=$(mktemp -d)
trap 'kill $(jobs -p) 2>/dev/null || true; rm -rf "$work"' EXIT

case "$img_in" in
  *.xz) echo "== 展開"; xz -dc "$img_in" >"$work/sd.img" ;;
  *) cp "$img_in" "$work/sd.img" ;;
esac
img=$work/sd.img

echo "== 1. 検査"
table=$(sfdisk -d "$img")
echo "$table"
echo "$table" | grep -q 'type=c' || { echo "1 つ目の領域が FAT32（type=c）ではありません" >&2; exit 1; }
echo "$table" | grep -q 'type=83' || { echo "2 つ目の領域が Linux（type=83）ではありません" >&2; exit 1; }
fw_start=$(echo "$table" | awk -F'[ ,=]+' '/type=c/ { for (i = 1; i <= NF; i++) if ($i == "start") print $(i + 1) }')
root_start=$(echo "$table" | awk -F'[ ,=]+' '/type=83/ { for (i = 1; i <= NF; i++) if ($i == "start") print $(i + 1) }')
fw="$img@@$((fw_start * 512))"
mdir -i "$fw" :: >"$out/firmware-files.txt"
cat "$out/firmware-files.txt"
for f in config.txt cmdline.txt start4.elf fixup4.dat bcm2711-rpi-4-b.dtb bcm2712-rpi-5-b.dtb; do
  mdir -i "$fw" "::/$f" >/dev/null 2>&1 || { echo "FAT の中に $f がありません" >&2; exit 1; }
done
mcopy -i "$fw" ::/config.txt "$work/config.txt"
mcopy -i "$fw" ::/cmdline.txt "$work/cmdline.txt"
cat "$work/config.txt" "$work/cmdline.txt"
grep -q '^arm_64bit=1' "$work/config.txt" || { echo "config.txt に arm_64bit=1 がありません" >&2; exit 1; }
kernel=$(sed -n 's/^kernel=//p' "$work/config.txt")
initrd=$(sed -n 's/^initramfs \([^ ]*\).*/\1/p' "$work/config.txt")
[ -n "$kernel" ] && [ -n "$initrd" ] || { echo "config.txt にカーネルか initramfs の指定がありません" >&2; exit 1; }
mcopy -i "$fw" "::/$kernel" "$work/kernel"
mcopy -i "$fw" "::/$initrd" "$work/initrd"
grep -q 'root=LABEL=onliposos-root' "$work/cmdline.txt" || { echo "cmdline.txt のルートの指定が違います" >&2; exit 1; }
# ルートの領域: ext4 で、印（growroot）と OnLiPosOS の目印がある
dd if="$img" of="$work/root.img" bs=512 skip="$root_start" status=none
debugfs -R 'cat /etc/onliposos-release' "$work/root.img" 2>/dev/null | grep -q 'OnLiPosOS' || { echo "ルートの中に OnLiPosOS の目印がありません" >&2; exit 1; }
debugfs -R 'stat /etc/onliposos/growroot' "$work/root.img" 2>/dev/null | grep -q '^Inode:' || { echo "ルートの領域を広げる印（growroot）がありません" >&2; exit 1; }
if debugfs -R 'stat /etc/onliposos/live' "$work/root.img" 2>/dev/null | grep -q '^Inode:'; then echo "USB 起動の印（live）が残っています" >&2; exit 1; fi
rm -f "$work/root.img"

# 手元の SD より大きい SD に書いたことにする
qemu-img resize -f raw "$img" +2G >/dev/null

if [ -w /dev/kvm ]; then accel=(-enable-kvm -cpu host); scale=1; else accel=(-cpu max); scale=4; fi
shot() {  # shot <名前>
  echo "screendump $work/$1.ppm" | socat - UNIX-CONNECT:"$work/mon.sock" >/dev/null
  sleep 1
  python3 -c "from PIL import Image; Image.open('$work/$1.ppm').save('$out/$1.png')" && echo "saved $1.png"
}
run() {  # run <名前> <待つ秒数...>
  local name=$1; shift
  rm -f "$work/mon.sock"
  qemu-system-aarch64 -machine virt,gic-version=max -m 3072 -smp 4 "${accel[@]}" \
    -kernel "$work/kernel" -initrd "$work/initrd" \
    -append "root=LABEL=onliposos-root rw rootwait console=tty0 console=ttyAMA0 net.ifnames=0 quiet splash loglevel=3 vt.global_cursor_default=0 systemd.journald.forward_to_console=1" \
    -drive file="$img",if=none,id=sd,format=raw -device virtio-blk-pci,drive=sd \
    -device virtio-gpu-pci -device qemu-xhci -device usb-kbd -device usb-tablet -display none \
    -nic user,model=virtio-net-pci \
    -monitor unix:"$work/mon.sock",server,nowait -serial file:"$out/$name-serial.log" &
  local pid=$! elapsed=0 w
  for w in "$@"; do
    sleep $((w * scale - elapsed)); elapsed=$((w * scale))
    kill -0 $pid 2>/dev/null || { echo "$name: QEMU が途中で終わりました" >&2; exit 1; }
    shot "$name-${w}s"
  done
  echo quit | socat - UNIX-CONNECT:"$work/mon.sock" >/dev/null 2>&1 || true
  wait $pid || true
}
check_client() {  # check_client <画面>
  python3 - "$out/$1" <<'PY'
import sys
from PIL import Image
im = Image.open(sys.argv[1]).convert("RGB").resize((160, 100))
light = sum(1 for p in im.getdata() if min(p) > 220) / (160 * 100)
print(f"{sys.argv[1]}: light pixels {light:.0%}")
sys.exit(0 if light > 0.3 else f"起動して Client が表示されませんでした（{sys.argv[1]} を確認）")
PY
}

echo "== 2. 起動（初回: ルートの領域を広げる）"
run first 20 60 120 180
grep -q 'growroot: ルートの領域' "$out/first-serial.log" \
  || { echo "ルートの領域が広がりませんでした（first-serial.log を確認）" >&2; exit 1; }
grep -q "OnLiPosOS のモード: installed" "$out/first-serial.log" \
  || { echo "インストール済みのモードで起動しませんでした（first-serial.log を確認）" >&2; exit 1; }
check_client first-180s.png

echo "== 3. 再起動（もう広げない）"
run second 20 90
if grep -q 'growroot: ルートの領域' "$out/second-serial.log"; then
  echo "2回目の起動でも領域を広げようとしました" >&2; exit 1
fi
check_client second-90s.png
ls -la "$out"
