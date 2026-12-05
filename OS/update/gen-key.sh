#!/bin/bash
# 更新の署名の鍵（Ed25519）を作る。**1回だけ**、配る人の手元で実行する。
#   OS/update/gen-key.sh <秘密鍵を書くファイル>
#
# - 秘密鍵（PEM）: GitHub の Secrets（ONLIPOS_UPDATE_SIGNING_KEY）に貼り、手元にも別の安全な場所に控える。
#   なくすと、すでに配った端末へ更新を送れなくなる（鍵を作り直して Client を入れ直すことになる）。リポジトリには入れない
# - 公開鍵: 表示された 1 行を OS/update/update-public-key.txt に書いて commit する
#   （Client の lib/os/update/update_manifest.dart の UpdateKeys.official も同じ値にする。test が一致を確かめる）
set -euo pipefail
out=${1:?使い方: gen-key.sh <秘密鍵を書くファイル>}
[ ! -e "$out" ] || { echo "$out がすでにあります。上書きしません" >&2; exit 1; }
umask 077
openssl genpkey -algorithm ed25519 -out "$out"
pub=$(openssl pkey -in "$out" -pubout -outform DER | tail -c 32 | base64 -w0)
echo "秘密鍵を $out に書きました（権限 600）。GitHub の Secrets「ONLIPOS_UPDATE_SIGNING_KEY」に中身を貼ってください。"
echo
echo "公開鍵（OS/update/update-public-key.txt と UpdateKeys.official に書く）:"
echo "$pub"
