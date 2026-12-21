#!/bin/bash
# OnLiPosOS の ISO を QEMU で起動し、画面を保存して確かめる。
#   OS/test/qemu-test.sh <ISO> <画面の保存先>
#   （arm64 の ISO は ARCH=arm64 を付ける。arm64 の機械で動かす。UEFI だけなので BIOS の試験はしない）
#
#  1. live    : USB 起動（UEFI）。起動メニュー → 起動ロゴ → Client（お試し中）
#  2. install : インストーラーを確認なしで動かし（onliposos.autoinstall）、仮想ディスクへ入れる。TPM あり
#  3. disk    : 入れたディスクから起動（UEFI + TPM でディスクを自動で開く）→ Client
#  4. mirror  : 2台のディスクへミラーで入れる → 両方つないで起動 → 1台目を外して残りの1台だけで起動
#  5. persist : 4GB の USB メモリに書いた ISO を「save to USB」で起動（保存用の領域を作って再起動）
#               → もう一度起動して保存ありで動くか、BIOS（レガシー）でも起動できるか
#  6. ztp     : USB の ONLIPOS-CFG にゼロタッチ設定ファイル（インストール）を置くと、起動メニューが自分で選び、
#               設定ファイルごとインストールする → 入れたディスクから起動すると Client が登録を始める
#               （つなぐ先のサーバーはないので、つなげない画面まで）
#  7. ztp-persist: 設定ファイル（USB に保存）で、保存用の領域を作って再起動 → 保存ありで Client が登録を始める
#
# 必要なもの: qemu-system-x86（arm64 は qemu-system-arm, qemu-efi-aarch64）, ovmf, swtpm, socat, xorriso, mtools, fdisk, python3-pil
set -euo pipefail
iso=$(realpath "$1")
out=$(realpath -m "$2")
mkdir -p "$out"
work=$(mktemp -d)
trap 'kill $(jobs -p) 2>/dev/null || true; rm -rf "$work"' EXIT

ARCH=${ARCH:-amd64}
# KVM が使えない（ソフトウェアで CPU を動かす）ときは、待つ時間を何倍かにする（画面の名前は元の秒数のまま）
scale=1
if [ "$ARCH" = arm64 ]; then
  qemu=qemu-system-aarch64
  serial=ttyAMA0
  code=/usr/share/AAVMF/AAVMF_CODE.fd
  vars_src=/usr/share/AAVMF/AAVMF_VARS.fd
else
  qemu=qemu-system-x86_64
  serial=ttyS0
  code=/usr/share/OVMF/OVMF_CODE_4M.fd
  vars_src=/usr/share/OVMF/OVMF_VARS_4M.fd
  [ -f "$code" ] || { code=/usr/share/OVMF/OVMF_CODE.fd; vars_src=/usr/share/OVMF/OVMF_VARS.fd; }
fi
cp "$vars_src" "$work/vars.fd"
for d in disk m1 m2 z; do qemu-img create -f qcow2 "$work/$d.qcow2" 32G >/dev/null; done

# TPM（swtpm）は QEMU が終わると一緒に終わるので、起動のたびに立ち上げる（中身は同じ場所に残る）
tpmdir=$work/tpm
mkdir -p "$tpmdir"
start_tpm() {
  rm -f "$work/tpm.sock"
  swtpm socket --tpm2 --tpmstate dir="$tpmdir" --ctrl type=unixio,path="$work/tpm.sock" --daemon
  for _ in $(seq 1 20); do [ -S "$work/tpm.sock" ] && return; sleep 0.2; done
  echo "swtpm を起動できません" >&2; exit 1
}

if [ "$ARCH" = arm64 ]; then
  accel=(-machine virt,gic-version=max -m 4096 -smp 4)
  if [ -w /dev/kvm ]; then accel+=(-enable-kvm -cpu host); else accel+=(-cpu max); scale=4; fi
  tpmdev=tpm-tis-device
  # virt には VGA がなく、USB（xhci）でキーボード・タッチ・光学ディスクをつなぐ
  video=(-device virtio-gpu-pci -device qemu-xhci -device usb-kbd -device usb-tablet)
else
  accel=(-machine q35 -m 4096 -smp 2)
  [ -w /dev/kvm ] && accel+=(-enable-kvm -cpu host)
  tpmdev=tpm-tis
  video=(-device virtio-vga -device virtio-keyboard-pci -device virtio-tablet-pci)
fi
common=("${accel[@]}"
  -drive if=pflash,format=raw,readonly=on,file="$code"
  -drive if=pflash,format=raw,file="$work/vars.fd"
  -chardev socket,id=chrtpm,path="$work/tpm.sock" -tpmdev emulator,id=tpm0,chardev=chrtpm -device $tpmdev,tpmdev=tpm0
  "${video[@]}" -display none
  -nic user,model=virtio-net-pci)
# 光学ディスク（ISO）をつなぐ引数。x86 は -cdrom、arm64 の virt は USB の光学ディスク
cdrom() { if [ "$ARCH" = arm64 ]; then echo "-drive if=none,id=cd,file=$1,media=cdrom,readonly=on,format=raw -device usb-storage,drive=cd,bootindex=0"; else echo "-cdrom $1"; fi; }
drive() { echo "-drive file=$work/$1.qcow2,if=virtio,format=qcow2"; }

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
  "$qemu" "${common[@]}" -monitor unix:"$work/mon.sock",server,nowait \
    -serial file:"$out/$name-serial.log" "$@" &
  local pid=$! elapsed=0
  for w in "${waits[@]}"; do
    sleep $((w * scale - elapsed)); elapsed=$((w * scale))
    kill -0 $pid 2>/dev/null || { echo "$name: QEMU が途中で終わりました" >&2; exit 1; }
    shot "$name-${w}s"
  done
  echo quit | socat - UNIX-CONNECT:"$work/mon.sock" >/dev/null 2>&1 || true
  wait $pid || true
}

echo "== 1. live"
run live 8 14 30 60 120 -- $(cdrom "$iso") $(drive disk)

# 本番と同じく USB の shim → GRUB から起動する（TPM の PCR 7 を本番と同じにするため）。
# 起動メニューだけを「確認なしでインストール」に差し替えた ISO を作る
xorriso -osirrox on -indev "$iso" -extract /boot/grub/grub.cfg "$work/grub.orig.cfg" >/dev/null 2>&1

install_to() {  # install_to <名前> <onliposos.autoinstall の値> <ディスク...>
  local name=$1 target=$2; shift 2
  sed -e 's/^set timeout=10/set timeout=1/' \
      -e "s#onliposos.mode=install#onliposos.mode=install onliposos.autoinstall=$target console=$serial systemd.journald.forward_to_console=1#" \
      -e 's/^set default=0/set default=install/' \
      "$work/grub.orig.cfg" >"$work/grub.cfg"
  grep -q autoinstall "$work/grub.cfg" || { echo "起動メニューを書き換えられませんでした" >&2; exit 1; }
  rm -f "$work/install.iso"
  xorriso -indev "$iso" -outdev "$work/install.iso" -boot_image any replay \
    -map "$work/grub.cfg" /boot/grub/grub.cfg >/dev/null 2>&1
  rm -f "$work/mon.sock"
  start_tpm
  local disks=() d
  for d in "$@"; do disks+=($(drive "$d")); done
  "$qemu" "${common[@]}" -monitor unix:"$work/mon.sock",server,nowait -serial file:"$out/$name-serial.log" \
    $(cdrom "$work/install.iso") "${disks[@]}" &
  local pid=$! i
  for i in $(seq 1 $((120 * scale))); do  # 最大20分（ソフトウェアで動かすときは何倍か）
    sleep 10
    kill -0 $pid 2>/dev/null || break
    [ $((i % 6)) -eq 3 ] && shot "$name-$((i * 10))s"
  done
  if kill -0 $pid 2>/dev/null; then
    shot "$name-timeout"; echo quit | socat - UNIX-CONNECT:"$work/mon.sock" >/dev/null || true
    echo "$name: インストールが$((20 * scale))分で終わりませんでした" >&2; exit 1
  fi
  wait $pid || true
  if ! grep -q "インストールが終わりました" "$out/$name-serial.log"; then
    echo "$name: インストールに失敗しました（$name-serial.log を確認）" >&2; exit 1
  fi
}

# TPM でディスクが開き、Client（明るい画面）まで進んだか
check_client() {  # check_client <画面>
  python3 - "$out/$1" <<'PY'
import sys
from PIL import Image
im = Image.open(sys.argv[1]).convert("RGB").resize((160, 100))
light = sum(1 for p in im.getdata() if min(p) > 220) / (160 * 100)
print(f"{sys.argv[1]}: light pixels {light:.0%}")
sys.exit(0 if light > 0.3 else f"ディスクから起動して Client が表示されませんでした（{sys.argv[1]} を確認）")
PY
}

echo "== 2. install"
install_to install /dev/vda disk

echo "== 3. disk"
# 前の段の起動順（USB から起動した記録）が UEFI の設定に残っていると、入れたディスクを探さないことがある（arm64 で確認）
cp "$vars_src" "$work/vars.fd"
run disk 6 12 20 45 90 150 -- $(drive disk)
check_client disk-150s.png

echo "== 4. mirror"
# 前の段の起動順（CD がない状態で起動した記録）が残らないよう、UEFI の設定を初めに戻す
cp "$vars_src" "$work/vars.fd"
install_to mirror-install /dev/vda,/dev/vdb m1 m2
cp "$vars_src" "$work/vars.fd"  # 前の起動の起動順を残さない
run mirror-both 20 90 150 -- $(drive m1) $(drive m2)
check_client mirror-both-150s.png
# 1台目が壊れた（外した）ときも、残りの1台で起動する
cp "$vars_src" "$work/vars.fd"  # 前の起動の起動順を残さない
run mirror-degraded 20 90 150 240 -- $(drive m2)
check_client mirror-degraded-240s.png

echo "== 5. persist"
cp "$vars_src" "$work/vars.fd"
# USB メモリ（4GB）に ISO を書いたのと同じものを作り、起動メニューを「save to USB」にする
sed -e 's/^set timeout=10/set timeout=1/' \
    -e "s#onliposos.persist=1#onliposos.persist=1 console=tty0 console=$serial systemd.journald.forward_to_console=1#" \
    -e 's/^set default=0/set default=persist/' \
    "$work/grub.orig.cfg" >"$work/grub.cfg"
grep -q 'default=persist' "$work/grub.cfg" || { echo "起動メニューを書き換えられませんでした" >&2; exit 1; }
rm -f "$work/usb.img"
xorriso -indev "$iso" -outdev "$work/usb.img" -boot_image any replay \
  -map "$work/grub.cfg" /boot/grub/grub.cfg >/dev/null 2>&1
truncate -s 4G "$work/usb.img"
usb=(-drive if=none,id=usb,file="$work/usb.img",format=raw -device qemu-xhci -device usb-storage,drive=usb,bootindex=0,removable=on)
# 1回目: 保存用の領域を作って再起動し、保存ありで立ち上がる
run persist-first 10 12 14 16 18 30 120 180 -- "${usb[@]}"
grep -q "保存用の領域を作りました" "$out/persist-first-serial.log" \
  || { echo "保存用の領域を作れませんでした（persist-first-serial.log を確認）" >&2; exit 1; }
grep -q "OnLiPosOS のモード: persistent" "$out/persist-first-serial.log" \
  || { echo "保存用の領域を作ったあと、保存ありで起動しませんでした" >&2; exit 1; }
check_client persist-first-180s.png
# 2回目: そのまま保存ありで起動する
run persist-again 20 90 -- "${usb[@]}"
grep -q "OnLiPosOS のモード: persistent" "$out/persist-again-serial.log" \
  || { echo "2回目の起動で保存ありになりませんでした" >&2; exit 1; }
check_client persist-again-90s.png
# キーボードもタッチもない PC: 起動メニューの既定を「Try」に戻しても（USB の中の grub.cfg を同じ長さで書き換える）、
# 保存用の領域があれば grub.cfg が自分で「save to USB」を選んで起動する
python3 - "$work/usb.img" <<'PY'
import sys
path = sys.argv[1]
old = b"\nset default=persist\n"
new = b"\nset default=0      \n"
assert len(old) == len(new)
data = open(path, "r+b")
chunk = 64 * 1024 * 1024
pos = 0
while True:  # xorriso は書き換えたファイルを ISO の後ろの方に置くので、頭から順に探す
    data.seek(pos)
    buf = data.read(chunk)
    if not buf:
        raise SystemExit("grub.cfg の中の既定の行が見つかりません")
    i = buf.find(old)
    if i >= 0:
        data.seek(pos + i)
        data.write(new)
        break
    pos += chunk - len(old)
data.close()
PY
run persist-auto 20 90 -- "${usb[@]}"
grep -q "OnLiPosOS のモード: persistent" "$out/persist-auto-serial.log" \
  || { echo "既定が Try でも、保存用の領域がある USB が自動で「save to USB」になりませんでした" >&2; exit 1; }
# BIOS（レガシー）でも起動できる（領域の表を書き換えても壊れていない）。arm64 は UEFI だけ
if [ "$ARCH" = amd64 ]; then
  saved=("${common[@]}")
  common=("${accel[@]}" -device virtio-vga -display none -device virtio-keyboard-pci -device virtio-tablet-pci -nic user,model=virtio-net-pci)
  run persist-bios 20 90 -- "${usb[@]}"
  grep -q "OnLiPosOS のモード: persistent" "$out/persist-bios-serial.log" \
    || { echo "BIOS で起動できませんでした（persist-bios-serial.log を確認）" >&2; exit 1; }
  common=("${saved[@]}")
fi

# ゼロタッチ設定ファイルを置いた USB メモリ（4GB）を作る。起動メニューは既定のまま（ファイルを見つけて自分で選ぶ）。
# 記録をシリアルに出す引数だけを足す
ztp_usb() {  # ztp_usb <os.mode> <シリアルに出す追加の引数>
  local extra=$2
  sed -e "s#onliposos.mode=ztp#onliposos.mode=ztp $extra console=tty0 console=$serial systemd.journald.forward_to_console=1#" \
      -e "s#onliposos.persist=1#onliposos.persist=1 console=tty0 console=$serial systemd.journald.forward_to_console=1#" \
      "$work/grub.orig.cfg" >"$work/grub.cfg"
  grep -q "onliposos.mode=ztp .*console=$serial" "$work/grub.cfg" \
    || { echo "起動メニューにゼロタッチの項目がありません" >&2; exit 1; }
  rm -f "$work/usb.img"
  xorriso -indev "$iso" -outdev "$work/usb.img" -boot_image any replay \
    -map "$work/grub.cfg" /boot/grub/grub.cfg >/dev/null 2>&1
  truncate -s 4G "$work/usb.img"
  # 3つ目の領域（ONLIPOS-CFG、FAT）に置く
  local start
  start=$(sfdisk -J "$work/usb.img" | python3 -c 'import json,sys; p=json.load(sys.stdin)["partitiontable"]["partitions"]; print(p[2]["start"])')
  [ -n "$start" ] || { echo "ONLIPOS-CFG の領域が見つかりません" >&2; exit 1; }
  mlabel -i "$work/usb.img@@$((start * 512))" -s :: | grep -q ONLIPOS-CFG \
    || { echo "3つ目の領域が ONLIPOS-CFG ではありません" >&2; exit 1; }
  mdir -i "$work/usb.img@@$((start * 512))" ::/README.txt >/dev/null || { echo "ONLIPOS-CFG に README.txt がありません" >&2; exit 1; }
  cat >"$work/onlipos-provision.json" <<JSON
{"format":"onlipos-provision","version":1,"server":"http://10.0.2.2:9","account":"ci","store":{"id":"store1","name":"試験店"},
 "os":{"mode":"$1"},"network":{"wifi":null,"eap":null,"wired_8021x":false,"ipv4":{"interface":"ethernet","method":"auto"}},
 "terminals":[{"id":"pos1","name":"レジ1","code":"ci-code"}]}
JSON
  mcopy -i "$work/usb.img@@$((start * 512))" "$work/onlipos-provision.json" ::/onlipos-provision.json
}

echo "== 6. ztp"
cp "$vars_src" "$work/vars.fd"
# 前の段の起動で TPM が DA lockout（認証の失敗が多いと止まる）になっていることがあるので、新しい TPM にする
tpmdir=$work/tpm-ztp
mkdir -p "$tpmdir"
ztp_usb install "onliposos.autoinstall=/dev/vda"
rm -f "$work/mon.sock"
start_tpm
"$qemu" "${common[@]}" -monitor unix:"$work/mon.sock",server,nowait -serial file:"$out/ztp-install-serial.log" \
  "${usb[@]}" $(drive z) &
pid=$!
for i in $(seq 1 $((120 * scale))); do
  sleep 10
  kill -0 $pid 2>/dev/null || break
  [ $((i % 6)) -eq 1 ] && shot "ztp-install-$((i * 10))s"
done
if kill -0 $pid 2>/dev/null; then
  shot ztp-install-timeout; echo quit | socat - UNIX-CONNECT:"$work/mon.sock" >/dev/null || true
  echo "ztp: インストールが終わりませんでした" >&2; exit 1
fi
wait $pid || true
for want in "ゼロタッチ設定ファイルを読みました" "ゼロタッチの起動: install" "OnLiPosOS のモード: install" "ゼロタッチ設定ファイルを入れました" "インストールが終わりました"; do
  grep -q "$want" "$out/ztp-install-serial.log" || { echo "ztp: 「$want」がありません（ztp-install-serial.log を確認）" >&2; exit 1; }
done
cp "$vars_src" "$work/vars.fd"
run ztp-disk 20 90 150 -- $(drive z)
check_client ztp-disk-150s.png
grep -q "OnLiPos ゼロタッチ: 端末の登録を始めます（pos1）" "$out/ztp-disk-serial.log" \
  || { echo "ztp: 入れたディスクで Client が設定ファイルを読みませんでした（ztp-disk-serial.log を確認）" >&2; exit 1; }

echo "== 7. ztp-persist"
cp "$vars_src" "$work/vars.fd"
ztp_usb persistent ""
run ztp-persist 30 120 200 300 -- "${usb[@]}"
for want in "ゼロタッチの起動: persistent" "保存用の領域を作りました" "OnLiPosOS のモード: persistent" "OnLiPos ゼロタッチ: 端末の登録を始めます（pos1）"; do
  grep -q "$want" "$out/ztp-persist-serial.log" || { echo "ztp-persist: 「$want」がありません（ztp-persist-serial.log を確認）" >&2; exit 1; }
done
check_client ztp-persist-300s.png

ls -la "$out"
