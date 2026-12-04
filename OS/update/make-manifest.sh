#!/bin/bash
# 更新の案内（update-manifest.json）を作って署名する。リリースの CI から呼ぶ。
#   OS/update/make-manifest.sh --out <出力先フォルダー> --key <秘密鍵.pem> \
#     --client-deb <.deb> --client-version <版> --client-url <.deb の URL> [--min-os <版>] [--notes <文>]
# 出力: <出力先>/update-manifest.json と update-manifest.json.sig（Ed25519 の署名を base64 にしたもの）
set -euo pipefail
client_deb="" client_version="" client_url="" min_os="" notes="" out="" key=""
while [ $# -gt 0 ]; do
  case "$1" in
    --out) out=$2 ;; --key) key=$2 ;;
    --client-deb) client_deb=$2 ;; --client-version) client_version=$2 ;; --client-url) client_url=$2 ;;
    --min-os) min_os=$2 ;; --notes) notes=$2 ;;
    *) echo "不明な引数: $1" >&2; exit 2 ;;
  esac
  shift 2
done
[ -n "$out" ] && [ -f "$key" ] && [ -f "$client_deb" ] && [ -n "$client_version" ] && [ -n "$client_url" ] \
  || { echo "引数が足りません（ヘッダーを見てください）" >&2; exit 2; }
mkdir -p "$out"
sha=$(sha256sum "$client_deb" | cut -d' ' -f1)
size=$(stat -c %s "$client_deb")
python3 - "$out/update-manifest.json" "$client_version" "$client_url" "$sha" "$size" "$min_os" "$notes" <<'PY'
import json, sys, datetime
path, version, url, sha, size, min_os, notes = sys.argv[1:8]
client = {"version": version, "url": url, "sha256": sha, "size": int(size), "notes": notes}
if min_os:
    client["min_os"] = min_os
manifest = {
    "format": 1,
    "channel": "stable",
    "issued_at": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
    "client": client,
}
open(path, "w", encoding="utf-8").write(json.dumps(manifest, ensure_ascii=False, indent=2, sort_keys=True) + "\n")
PY
openssl pkeyutl -sign -inkey "$key" -rawin -in "$out/update-manifest.json" | base64 -w0 >"$out/update-manifest.json.sig"
# 公開鍵で確かめ直してから出す（鍵の取り違えを配る前に見つける）
"$(dirname "$0")/verify.sh" "$out/update-manifest.json" "$out/update-manifest.json.sig" <(openssl pkey -in "$key" -pubout)
echo "作りました: $out/update-manifest.json"
