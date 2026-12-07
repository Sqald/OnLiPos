#!/bin/bash
# OS 自体の更新の一式（OS/rootfs の、触ってよい場所だけ）を作って署名する。リリースの CI から呼ぶ。
#   OS/update/make-os-bundle.sh --out <出力先フォルダー> --key <秘密鍵.pem> [--version <版>]
# 出力: <出力先>/onliposos-os_<版>.tar.zst と、その署名 onliposos-os_<版>.tar.zst.sig（Ed25519 を base64 にしたもの）
# 取り込む側（OS/rootfs/usr/sbin/onliposos-os-update）が同じ「触ってよい場所」で検査し直すので、
# ここでは、その一覧（ALLOWED）をそのスクリプトから読んで使う。
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
os=$(cd "$here/.." && pwd)
out="" key="" version=$(tr -d '[:space:]' <"$os/VERSION")
while [ $# -gt 0 ]; do
  case "$1" in
    --out) out=$2 ;; --key) key=$2 ;; --version) version=$2 ;;
    *) echo "不明な引数: $1" >&2; exit 2 ;;
  esac
  shift 2
done
[ -n "$out" ] && [ -f "$key" ] || { echo "使い方: make-os-bundle.sh --out <フォルダー> --key <秘密鍵.pem> [--version <版>]" >&2; exit 2; }
allowed=$(sed -n "s/^ALLOWED='\(.*\)'\$/\1/p" "$os/rootfs/usr/sbin/onliposos-os-update")
[ -n "$allowed" ] || { echo "ALLOWED を読めません" >&2; exit 1; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir "$work/stage"
# OS/rootfs のうち、触ってよい場所に当たるファイルだけを写す（sudoers・Live の印・hostname などは入らない）
# GRUB の設定は入れない: 1.1.6 までの端末は、一式に入っているだけで update-grub を動かし、
# USB から起動している端末では失敗して更新できない。変えるときは、新しいインストールで配る
( cd "$os/rootfs" && find . -type f -printf '%P\n' | grep -E "$allowed" | grep -v '^etc/default/grub\.d/' | sort ) >"$work/files"
while IFS= read -r f; do
  mkdir -p "$work/stage/$(dirname "$f")"
  cp -p "$os/rootfs/$f" "$work/stage/$f"
done <"$work/files"
# 版を書いたファイル（build.sh が ISO に入れるものと同じ書き方）
mkdir -p "$work/stage/etc"
cat >"$work/stage/etc/onliposos-release" <<EOF
NAME="OnLiPosOS"
VERSION="$version"
ID=onliposos
ID_LIKE=debian
HOME_URL="https://github.com/Sqald/OnLiPos"
EOF
chmod 644 "$work/stage/etc/onliposos-release"

mkdir -p "$out"
out=$(cd "$out" && pwd) # 下で cd するので、相対パスで渡されても動くように
bundle="$out/onliposos-os_${version}.tar.zst"
( cd "$work/stage" && tar --zstd --owner=0 --group=0 --numeric-owner --sort=name --mtime=@0 -cf "$bundle" etc usr )
openssl pkeyutl -sign -inkey "$key" -rawin -in "$bundle" | base64 -w0 >"$bundle.sig"
openssl pkey -in "$key" -pubout >"$work/pub.pem"
"$here/verify.sh" "$bundle" "$bundle.sig" "$work/pub.pem"
echo "作りました: $bundle（$(wc -l <"$work/files") ファイル）"
