#!/bin/bash
# リリースの CI で、署名の秘密鍵（Secrets の ONLIPOS_UPDATE_SIGNING_KEY を環境変数 SIGNING_KEY で受け取る）を
# ファイルに書き、リポジトリの公開鍵と合うことを確かめる。
#   SIGNING_KEY=... OS/update/ci-key.sh <秘密鍵を書くファイル>
# 終了コード: 0 = 使える / 3 = 鍵がない（呼ぶ側が、更新を配らずに続けるか止めるかを決める）/ 1 = 鍵が合わない
set -euo pipefail
out=${1:?使い方: ci-key.sh <秘密鍵を書くファイル>}
here=$(cd "$(dirname "$0")" && pwd)
repo=$(cd "$here/../.." && pwd)
[ -n "${SIGNING_KEY:-}" ] || { echo "Secrets の ONLIPOS_UPDATE_SIGNING_KEY がありません（OS/update/README.md）" >&2; exit 3; }
pub=$(tr -d '[:space:]' <"$here/update-public-key.txt")
[ -n "$pub" ] || { echo "OS/update/update-public-key.txt が空です（OS/update/README.md）" >&2; exit 3; }
umask 077
printf '%s\n' "$SIGNING_KEY" >"$out"
actual=$(openssl pkey -in "$out" -pubout -outform DER | tail -c 32 | base64 -w0)
[ "$actual" = "$pub" ] || { rm -f "$out"; echo "Secrets の秘密鍵が、update-public-key.txt の公開鍵と合いません" >&2; exit 1; }
grep -q "official = '$pub'" "$repo/Client/onlipos/lib/os/update/update_manifest.dart" \
  || { rm -f "$out"; echo "Client の UpdateKeys.official が update-public-key.txt と違います" >&2; exit 1; }
