#!/bin/bash
# 更新の案内の署名を確かめる。
#   OS/update/verify.sh <update-manifest.json> <update-manifest.json.sig> <公開鍵.pem>
set -euo pipefail
manifest=$1 sig=$2 pub=$3
tmp=$(mktemp)
trap 'rm -f "$tmp"' EXIT
base64 -d "$sig" >"$tmp"
openssl pkeyutl -verify -pubin -inkey "$pub" -rawin -in "$manifest" -sigfile "$tmp" >/dev/null \
  || { echo "署名が合いません: $manifest" >&2; exit 1; }
