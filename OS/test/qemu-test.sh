#!/bin/bash
# OnLiPosOS の ISO を QEMU で起動し、画面を保存して確かめる。
#   OS/test/qemu-test.sh <ISO> <画面の保存先>
#
#  1. live    : USB 起動（UEFI）。起動メニュー → 起動ロゴ → Client（お試し中）
#  2. install : インストーラーを確認なしで動かし（onliposos.autoinstall）、仮想ディスクへ入れる。TPM あり
#  3. disk    : 入れたディスクから起動（UEFI + TPM でディスクを自動で開く）→ Client
#
# 必要なもの: qemu-system-x86, ovmf, swtpm, socat, xorriso, python3-pil
set -euo pipefail
iso=$(realpath "$1")
out=$(realpath -m "$2")
mkdir -p "$out"
work=$(mktemp -d)
trap 'kill $(jobs -p) 2>/dev/null || true; rm -rf "$work"' EXIT

code=/usr/share/OVMF/OVMF_CODE_4M.fd
vars_src=/usr/share/OVMF/OVMF_VARS_4M.fd
[ -f "$code" ] || { code=/usr/share/OVMF/OVMF_CODE.fd; vars_src=/usr/share/OVMF/OVMF_VARS.fd; }
cp "$vars_src" "$work/vars.fd"
qemu-img create -f qcow2 "$work/disk.qcow2" 32G >/dev/null

# TPM（swtpm）は QEMU が終わると一緒に終わるので、起動のたびに立ち上げる（中身は同じ場所に残る）
mkdir -p "$work/tpm"
start_tpm() {
  rm -f "$work/tpm.sock"
  swtpm socket --tpm2 --tpmstate dir="$work/tpm" --ctrl type=unixio,path="$work/tpm.sock" --daemon
  for _ in $(seq 1 20); do [ -S "$work/tpm.sock" ] && return; sleep 0.2; done
  echo "swtpm を起動できません" >&2; exit 1
}

accel=(-machine q35 -m 4096 -smp 2)
[ -w /dev/kvm ] && accel+=(-enable-kvm -cpu host)
common=("${accel[@]}"
  -drive if=pflash,format=raw,readonly=on,file="$code"
  -drive if=pflash,format=raw,file="$work/vars.fd"
  -chardev socket,id=chrtpm,path="$work/tpm.sock" -tpmdev emulator,id=tpm0,chardev=chrtpm -device tpm-tis,tpmdev=tpm0
  -device virtio-vga -display none -device virtio-keyboard-pci -device virtio-tablet-pci
  -nic user,model=virtio-net-pci
  -drive file="$work/disk.qcow2",if=virtio,format=qcow2)

shot() {  # shot <名前>
  echo "screendump $work/$1.ppm" | socat - UNIX-CONNECT:"$work/mon.sock" >/dev/null
  sleep 1
  python3 -c "from PIL import Image; Image.open('$work/$1.ppm').save('$out/$1.png')" && echo "saved $1.png"
}

run() {  # run <名前> <待つ秒数...> -- <QEMU の追加引数>
  local name=$1; shift
  local waits=()
  while [ "$1" != "--" ]; do waits+=("$1"); shift; done; shift
  rm -f "$work/mon.sock"
  start_tpm
  qemu-system-x86_64 "${common[@]}" -monitor unix:"$work/mon.sock",server,nowait \
    -serial file:"$out/$name-serial.log" "$@" &
  local pid=$! elapsed=0
  for w in "${waits[@]}"; do
    sleep $((w - elapsed)); elapsed=$w
    kill -0 $pid 2>/dev/null || { echo "$name: QEMU が途中で終わりました" >&2; exit 1; }
    shot "$name-${w}s"
  done
  echo quit | socat - UNIX-CONNECT:"$work/mon.sock" >/dev/null 2>&1 || true
  wait $pid || true
}

echo "== 1. live"
run live 8 14 30 60 120 -- -cdrom "$iso"

echo "== 2. install"
# 本番と同じく USB の shim → GRUB から起動する（TPM の PCR 7 を本番と同じにするため）。
# 起動メニューだけを「確認なしでインストール」に差し替えた ISO を作る
xorriso -osirrox on -indev "$iso" -extract /boot/grub/grub.cfg "$work/grub.orig.cfg" >/dev/null 2>&1
sed -e 's/^set timeout=10/set timeout=1/' \
    -e 's#onliposos.mode=install#onliposos.mode=install onliposos.autoinstall=/dev/vda console=ttyS0 systemd.journald.forward_to_console=1#' \
    -e 's/^set default=0/set default=install/' \
    "$work/grub.orig.cfg" >"$work/grub.cfg"
grep -q autoinstall "$work/grub.cfg" || { echo "起動メニューを書き換えられませんでした" >&2; exit 1; }
xorriso -indev "$iso" -outdev "$work/install.iso" -boot_image any replay \
  -map "$work/grub.cfg" /boot/grub/grub.cfg >/dev/null 2>&1
rm -f "$work/mon.sock"
start_tpm
qemu-system-x86_64 "${common[@]}" -monitor unix:"$work/mon.sock",server,nowait -serial file:"$out/install-serial.log" \
  -cdrom "$work/install.iso" &
pid=$!
for i in $(seq 1 120); do  # 最大20分
  sleep 10
  kill -0 $pid 2>/dev/null || break
  [ $((i % 6)) -eq 3 ] && shot "install-$((i * 10))s"
done
if kill -0 $pid 2>/dev/null; then
  shot install-timeout; echo quit | socat - UNIX-CONNECT:"$work/mon.sock" >/dev/null || true
  echo "インストールが20分で終わりませんでした" >&2; exit 1
fi
wait $pid || true
if ! grep -q "インストールが終わりました" "$out/install-serial.log"; then
  echo "インストールに失敗しました（install-serial.log を確認）" >&2; exit 1
fi

echo "== 3. disk"
run disk 6 12 20 45 90 150 --

# TPM でディスクが開き、Client（明るい画面）まで進んだか
python3 - "$out/disk-150s.png" <<'PY'
import sys
from PIL import Image
im = Image.open(sys.argv[1]).convert("RGB").resize((160, 100))
light = sum(1 for p in im.getdata() if min(p) > 220) / (160 * 100)
print(f"light pixels: {light:.0%}")
sys.exit(0 if light > 0.3 else "ディスクから起動して Client が表示されませんでした（disk-150s.png を確認）")
PY

ls -la "$out"
