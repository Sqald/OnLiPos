#!/bin/bash
# OS 自体の更新（rootfs/usr/sbin/onliposos-os-update と OS/update/make-os-bundle.sh）の試験。
# ONLIPOS_ROOT で / の位置を差し替えるので、root・ISO は要らない（tar・zstd・openssl が要る）
#   OS/test/os-update-test.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
helper="$here/../rootfs/usr/sbin/onliposos-os-update"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok  $1"; else echo "NG  $1（期待: $2 / 実際: $3）"; fails=$((fails + 1)); fi; }
rc() { "$@" >/dev/null 2>&1; echo $?; }
# 拒否されたこと（終了コード 1）と、意図した理由のメッセージが出ていることを確かめる
refused() { # 名前 理由に含まれる文字 一式 署名
  local msg code
  msg=$("$helper" apply "$3" "$4" 2>&1 >/dev/null); code=$?
  if [ "$code" = 1 ] && printf '%s' "$msg" | grep -qF -- "$2"; then echo "ok  $1"; else echo "NG  $1（終了コード $code / 理由: $msg）"; fails=$((fails + 1)); fi
}

export ONLIPOS_ROOT="$tmp/root" ONLIPOS_BOOT_ID=boot-1
R=$ONLIPOS_ROOT
newroot() {
  rm -rf "$R"
  mkdir -p "$R/etc/onliposos" "$R/usr/lib/onliposos" "$R/usr/share/onliposos" "$R/var/lib/onliposos"
  printf 'NAME="OnLiPosOS"\nVERSION="1.0.0"\n' >"$R/etc/onliposos-release"
  echo OLD >"$R/etc/onliposos/sway.config"
  printf '#!/bin/sh\necho old\n' >"$R/usr/lib/onliposos/start-client"
  chmod 755 "$R/usr/lib/onliposos/start-client"
  cp "$tmp/pub.pem" "$R/usr/share/onliposos/update-key.pem"
  export ONLIPOS_BOOT_ID=boot-1
}
ver() { sed -n 's/^VERSION="\(.*\)"$/\1/p' "$R/etc/onliposos-release"; }
field() { "$helper" status | sed -n "s/^$1=//p"; }

"$here/../update/gen-key.sh" "$tmp/key.pem" >/dev/null
openssl pkey -in "$tmp/key.pem" -pubout -out "$tmp/pub.pem"
"$here/../update/gen-key.sh" "$tmp/other.pem" >/dev/null

# 配る側の本物のスクリプトで 1.1.0 の一式を作る
"$here/../update/make-os-bundle.sh" --out "$tmp/b110" --key "$tmp/key.pem" --version 1.1.0 >/dev/null
B="$tmp/b110/onliposos-os_1.1.0.tar.zst"
# リリースの CI は --out を相対パスで渡す
( cd "$tmp" && "$here/../update/make-os-bundle.sh" --out rel --key key.pem --version 1.1.0 >/dev/null )
check "出力先を相対パスで渡しても作られる" 1 "$([ -s "$tmp/rel/onliposos-os_1.1.0.tar.zst.sig" ] && echo 1 || echo 0)"
check "一式が作られる" 1 "$([ -s "$B" ] && [ -s "$B.sig" ] && echo 1 || echo 0)"
check "sudoers・Live の印・hosts は入らない" 0 "$(tar --zstd -tf "$B" | grep -cE 'sudoers|etc/onliposos/live|etc/hosts|etc/hostname')"
check "版のファイルが入る" 1 "$(tar --zstd -tf "$B" | grep -c '^etc/onliposos-release$')"
check "ISO に入れる版のファイルと同じ書き方" 1 "$(
  expected=$(sed -n '/onliposos-release" <<EOF/,/^EOF$/p' "$here/../build-common.sh" | sed '1d;$d' | sed 's/\$VERSION/1.1.0/')
  actual=$(tar --zstd -xOf "$B" etc/onliposos-release)
  [ "$expected" = "$actual" ] && echo 1 || echo 0
)"

# 作る側が、ほかの案内の項目を引き継げる
echo fake >"$tmp/c.deb"
echo fake-arm >"$tmp/c-arm64.deb"
"$here/../update/make-manifest.sh" --out "$tmp/ma" --key "$tmp/key.pem" --client-deb "$tmp/c.deb" --client-version 1.4.0 --client-url https://e.com/c.deb --client-arm64-deb "$tmp/c-arm64.deb" --client-arm64-url https://e.com/c-arm64.deb >/dev/null
"$here/../update/make-manifest.sh" --out "$tmp/mb" --key "$tmp/key.pem" --os-bundle "$B" --os-version 1.1.0 --os-url https://e.com/os.tar.zst --merge-from "$tmp/ma/update-manifest.json" >/dev/null
check "arm64 の Client の項目も別の .deb として入り、引き継がれる" "https://e.com/c.deb https://e.com/c-arm64.deb 1.1.0" "$(python3 -c "import json;m=json.load(open('$tmp/mb/update-manifest.json'));print(m['client']['url'], m['client_arm64']['url'], m['os']['version'])")"
"$here/../update/make-manifest.sh" --out "$tmp/m1" --key "$tmp/key.pem" --client-deb "$tmp/c.deb" --client-version 1.4.0 --client-url https://e.com/c.deb >/dev/null
"$here/../update/make-manifest.sh" --out "$tmp/m2" --key "$tmp/key.pem" --os-bundle "$B" --os-version 1.1.0 --os-url https://e.com/os.tar.zst --merge-from "$tmp/m1/update-manifest.json" >/dev/null
check "OS だけ配ると、Client の項目は前の案内から引き継ぐ" "1.4.0 1.1.0" "$(python3 -c "import json;m=json.load(open('$tmp/m2/update-manifest.json'));print(m['client']['version'], m['os']['version'])")"
"$here/../update/make-manifest.sh" --out "$tmp/m3" --key "$tmp/key.pem" >/dev/null 2>&1
check "どちらも指定しなければ作らない" 2 $?

# 取り込み
newroot
check "更新前: 待ちなし・戻せない" "no no 1.0.0" "$(echo "$(field pending) $(field rollback) $(field version)")"
out=$("$helper" apply "$B" "$B.sig" 2>&1); code=$?
check "署名の合う新しい一式は取り込める" "0 OK 1.1.0" "$code $out"
check "版が新しくなる" 1.1.0 "$(ver)"
check "置き換えたファイルが新しくなる" 1 "$([ "$(cat "$R/etc/onliposos/sway.config")" != OLD ] && echo 1 || echo 0)"
check "新しく足したファイルが入る" 1 "$([ -x "$R/usr/lib/onliposos/client-select" ] && echo 1 || echo 0)"
check "更新後は確認待ち・戻せる" "yes yes" "$(echo "$(field pending) $(field rollback)")"
refused "確認前に、続けて取り込むことはできない" "確認が済んでいません" "$B" "$B.sig"
"$helper" confirm
check "取り込んだ起動のうちは確認しても、確認済みにならない" yes "$(field pending)"
export ONLIPOS_BOOT_ID=boot-2
"$helper" confirm
check "再起動後に確認すると、確認済みになる" no "$(field pending)"
refused "同じ版・古い版は取り込まない" "新しくない" "$B" "$B.sig"

# 戻す
"$helper" rollback >/dev/null
check "戻すと元のファイルと版に戻る" "OLD 1.0.0" "$(cat "$R/etc/onliposos/sway.config") $(ver)"
check "足したファイルは消える" 0 "$([ -e "$R/usr/lib/onliposos/client-select" ] && echo 1 || echo 0)"
check "戻したあとは戻せない" 1 "$(rc "$helper" rollback)"

# 起動の見守り（guard）
newroot
"$helper" apply "$B" "$B.sig" >/dev/null
"$helper" guard
check "更新後の最初の起動は通す" "yes 1.1.0" "$(echo "$(field pending) $(ver)")"
"$helper" guard
check "確認されないまま 2 回目の起動なら戻す" "no 1.0.0 OLD" "$(echo "$(field pending) $(ver) $(cat "$R/etc/onliposos/sway.config")")"
check "戻した理由が残る" 1 "$(field last_result | grep -c '確認できなかった')"
newroot
"$helper" apply "$B" "$B.sig" >/dev/null
"$helper" guard; ONLIPOS_BOOT_ID=boot-2 "$helper" confirm; "$helper" guard
check "確認されたあとの起動は、そのまま通す" "no 1.1.0" "$(echo "$(field pending) $(ver)")"

# 拒否するもの
newroot
cp "$B" "$tmp/tampered.tar.zst"; printf 'x' | dd of="$tmp/tampered.tar.zst" bs=1 seek=100 conv=notrunc 2>/dev/null
refused "書き換えた一式は拒否" "署名が合いません" "$tmp/tampered.tar.zst" "$B.sig"
openssl pkeyutl -sign -inkey "$tmp/other.pem" -rawin -in "$B" | base64 -w0 >"$tmp/other.sig"
refused "別の鍵の署名は拒否" "署名が合いません" "$B" "$tmp/other.sig"
check "拒否したら何も変えない" "1.0.0 OLD no" "$(echo "$(ver) $(cat "$R/etc/onliposos/sway.config") $(field pending)")"
rm "$R/usr/share/onliposos/update-key.pem"
refused "鍵がなければ拒否" "鍵が入っていない" "$B" "$B.sig"

# 署名は合っていても、触ってはいけない中身は拒否（作る側の取り違え・悪意のある一式）
craft() { # 名前 版 ファイル=中身... （ファイルの権限は 644）
  local name=$1 version=$2; shift 2
  rm -rf "$tmp/c-$name"; mkdir -p "$tmp/c-$name/etc"
  printf 'NAME="OnLiPosOS"\nVERSION="%s"\n' "$version" >"$tmp/c-$name/etc/onliposos-release"
  for kv in "$@"; do
    mkdir -p "$tmp/c-$name/$(dirname "${kv%%=*}")"; printf '%s\n' "${kv#*=}" >"$tmp/c-$name/${kv%%=*}"
  done
  ( cd "$tmp/c-$name" && tar --zstd --owner=0 --group=0 --numeric-owner -cf "$tmp/$name.tar.zst" . )
  openssl pkeyutl -sign -inkey "$tmp/key.pem" -rawin -in "$tmp/$name.tar.zst" | base64 -w0 >"$tmp/$name.sig"
}
newroot
craft sudoers 1.2.0 "etc/sudoers.d/evil=pos ALL=(ALL) NOPASSWD: ALL"
refused "sudoers を書く一式は拒否" "触ってはいけない場所" "$tmp/sudoers.tar.zst" "$tmp/sudoers.sig"
craft passwd 1.2.0 "etc/passwd=root::0:0::/:/bin/sh"
refused "passwd を書く一式は拒否" "触ってはいけない場所" "$tmp/passwd.tar.zst" "$tmp/passwd.sig"
craft badsyntax 1.2.0 "usr/lib/onliposos/broken=#!/bin/sh
if then"
refused "文法の誤ったスクリプトは拒否" "文法が正しくありません" "$tmp/badsyntax.tar.zst" "$tmp/badsyntax.sig"
craft setuid 1.2.0 "usr/lib/onliposos/x=#!/bin/sh"
chmod 4755 "$tmp/c-setuid/usr/lib/onliposos/x"; ( cd "$tmp/c-setuid" && tar --zstd --owner=0 --group=0 --numeric-owner -cf "$tmp/setuid.tar.zst" . )
openssl pkeyutl -sign -inkey "$tmp/key.pem" -rawin -in "$tmp/setuid.tar.zst" | base64 -w0 >"$tmp/setuid.sig"
refused "setuid を含む一式は拒否" "setuid" "$tmp/setuid.tar.zst" "$tmp/setuid.sig"
craft link 1.2.0 "usr/lib/onliposos/x=#!/bin/sh"
ln -s /etc/passwd "$tmp/c-link/usr/lib/onliposos/y"; ( cd "$tmp/c-link" && tar --zstd --owner=0 --group=0 --numeric-owner -cf "$tmp/link.tar.zst" . )
openssl pkeyutl -sign -inkey "$tmp/key.pem" -rawin -in "$tmp/link.tar.zst" | base64 -w0 >"$tmp/link.sig"
refused "シンボリックリンクを含む一式は拒否" "通常のファイル・フォルダー以外" "$tmp/link.tar.zst" "$tmp/link.sig"
craft trav 1.2.0 "usr/lib/onliposos/x=#!/bin/sh"
( cd "$tmp/c-trav" && tar --zstd --owner=0 --group=0 --numeric-owner --transform='s,^\./,../,' -cf "$tmp/trav.tar.zst" . )
openssl pkeyutl -sign -inkey "$tmp/key.pem" -rawin -in "$tmp/trav.tar.zst" | base64 -w0 >"$tmp/trav.sig"
refused "../ を含む一式は拒否" "不正なパス" "$tmp/trav.tar.zst" "$tmp/trav.sig"
craft ok 1.2.0 "usr/lib/onliposos/fine=#!/bin/sh
echo fine"
check "触ってよい場所だけの一式は取り込める" 0 "$(rc "$helper" apply "$tmp/ok.tar.zst" "$tmp/ok.sig")"
check "どの拒否でも、権限のないファイルは増えていない" 0 "$(find "$R/etc" -name 'passwd' -o -name 'evil' | wc -l)"

# initramfs・GRUB の作り直し（update-grub などは失敗する偽物に差し替える）
check "配る一式に GRUB の設定は入らない（古い端末が update-grub を動かさないように）" 0 "$(tar --zstd -tf "$B" | grep -c '^etc/default/grub')"
mkdir "$tmp/bin"
printf '#!/bin/sh\nexit 1\n' >"$tmp/bin/update-grub"; chmod 755 "$tmp/bin/update-grub"
craft grub 1.3.0 "etc/default/grub.d/onliposos.cfg=GRUB_TIMEOUT=0"
rebuild() { PATH="$tmp/bin:$PATH" ONLIPOS_TEST_REBUILD=1 rc "$helper" apply "$tmp/grub.tar.zst" "$tmp/grub.sig"; }
newroot
check "GRUB の設定が変わり、作り直しに失敗したら戻す" "1 1.0.0" "$(rebuild) $(ver)"
newroot
mkdir -p "$R/etc/default/grub.d"; echo "GRUB_TIMEOUT=0" >"$R/etc/default/grub.d/onliposos.cfg"
check "中身が同じなら、GRUB は作り直さない" "0 1.3.0" "$(rebuild) $(ver)"
newroot
touch "$R/etc/onliposos/live"
check "USB からの起動では、GRUB を作り直さない" "0 1.3.0" "$(rebuild) $(ver)"

[ "$fails" -eq 0 ] && echo "全部通りました" || { echo "失敗 $fails 件"; exit 1; }
