#!/bin/bash
# 更新の案内の署名（OS/update の gen-key.sh・make-manifest.sh・verify.sh）の試験。openssl だけで動く
#   OS/test/update-sign-test.sh
set -u
here=$(cd "$(dirname "$0")/../update" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
fails=0
check() { if [ "$2" = "$3" ]; then echo "ok  $1"; else echo "NG  $1（期待: $2 / 実際: $3）"; fails=$((fails + 1)); fi; }

pub=$("$here/gen-key.sh" "$tmp/key.pem" | tail -n1)
check "公開鍵は base64 の 32 バイト" 32 "$(printf %s "$pub" | base64 -d | wc -c)"
check "鍵を上書きしない" 1 "$("$here/gen-key.sh" "$tmp/key.pem" >/dev/null 2>&1; echo $(($? == 0 ? 0 : 1)))"
check "秘密鍵の権限は 600" 600 "$(stat -c %a "$tmp/key.pem")"

echo fake >"$tmp/c.deb"
"$here/make-manifest.sh" --out "$tmp/o" --key "$tmp/key.pem" --client-deb "$tmp/c.deb" \
  --client-version 1.4.0 --client-url https://example.com/c.deb --min-os 1.0.0 --notes "試験" >/dev/null
check "案内が作られる" 1 "$([ -s "$tmp/o/update-manifest.json" ] && [ -s "$tmp/o/update-manifest.json.sig" ] && echo 1 || echo 0)"
check "署名は 64 バイト" 64 "$(base64 -d "$tmp/o/update-manifest.json.sig" | wc -c)"
check "SHA-256 が案内に入る" "$(sha256sum "$tmp/c.deb" | cut -d' ' -f1)" "$(python3 -c "import json;print(json.load(open('$tmp/o/update-manifest.json'))['client']['sha256'])")"

openssl pkey -in "$tmp/key.pem" -pubout -out "$tmp/pub.pem"
"$here/verify.sh" "$tmp/o/update-manifest.json" "$tmp/o/update-manifest.json.sig" "$tmp/pub.pem" 2>/dev/null
check "正しい署名は通る" 0 $?
sed 's/1.4.0/9.9.9/' "$tmp/o/update-manifest.json" >"$tmp/changed.json"
"$here/verify.sh" "$tmp/changed.json" "$tmp/o/update-manifest.json.sig" "$tmp/pub.pem" 2>/dev/null
check "書き換えた案内は通らない" 1 $?
"$here/gen-key.sh" "$tmp/other.pem" >/dev/null
openssl pkey -in "$tmp/other.pem" -pubout -out "$tmp/other-pub.pem"
"$here/verify.sh" "$tmp/o/update-manifest.json" "$tmp/o/update-manifest.json.sig" "$tmp/other-pub.pem" 2>/dev/null
check "別の鍵では通らない" 1 $?
"$here/make-manifest.sh" --out "$tmp/o2" --key "$tmp/key.pem" --client-deb "$tmp/c.deb" >/dev/null 2>&1
check "引数が足りなければ作らない" 2 $?

[ "$fails" -eq 0 ] && echo "全部通りました" || { echo "失敗 $fails 件"; exit 1; }
