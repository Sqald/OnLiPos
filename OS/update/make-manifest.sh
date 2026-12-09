#!/bin/bash
# 更新の案内（update-manifest.json）を作って署名する。リリースの CI から呼ぶ。
#   OS/update/make-manifest.sh --out <出力先フォルダー> --key <秘密鍵.pem> \
#     [--client-deb <.deb> --client-version <版> --client-url <.deb の URL> [--min-os <版>] [--notes <文>]] \
#     [--client-arm64-deb <.deb> --client-arm64-url <.deb の URL>   （arm64 用。版・最低の OS・説明は Client と同じ）] \
#     [--os-bundle <.tar.zst> --os-version <版> --os-url <一式の URL> [--os-notes <文>]] \
#     [--merge-from <前の update-manifest.json>]
# Client と OS は別々のリリースで配るので、どちらか片方だけ指定したときは、--merge-from の前の案内から
# もう片方をそのまま引き継ぐ（署名はこの案内全体にかけ直す）。
# 出力: <出力先>/update-manifest.json と update-manifest.json.sig（Ed25519 の署名を base64 にしたもの）
set -euo pipefail
client_deb="" client_version="" client_url="" min_os="" notes="" out="" key=""
os_bundle="" os_version="" os_url="" os_notes="" merge_from="" client_arm64_deb="" client_arm64_url=""
while [ $# -gt 0 ]; do
  case "$1" in
    --out) out=$2 ;; --key) key=$2 ;;
    --client-deb) client_deb=$2 ;; --client-version) client_version=$2 ;; --client-url) client_url=$2 ;;
    --min-os) min_os=$2 ;; --notes) notes=$2 ;;
    --os-bundle) os_bundle=$2 ;; --os-version) os_version=$2 ;; --os-url) os_url=$2 ;; --os-notes) os_notes=$2 ;;
    --merge-from) merge_from=$2 ;;
    --client-arm64-deb) client_arm64_deb=$2 ;; --client-arm64-url) client_arm64_url=$2 ;;
    *) echo "不明な引数: $1" >&2; exit 2 ;;
  esac
  shift 2
done
[ -n "$out" ] && [ -f "$key" ] || { echo "引数が足りません（ヘッダーを見てください）" >&2; exit 2; }
if [ -n "$client_deb" ]; then
  [ -f "$client_deb" ] && [ -n "$client_version" ] && [ -n "$client_url" ] || { echo "Client の引数が足りません" >&2; exit 2; }
fi
if [ -n "$client_arm64_deb" ]; then
  [ -f "$client_arm64_deb" ] && [ -n "$client_arm64_url" ] && [ -n "$client_deb" ] || { echo "arm64 の Client の引数が足りません（amd64 の Client と一緒に指定します）" >&2; exit 2; }
fi
if [ -n "$os_bundle" ]; then
  [ -f "$os_bundle" ] && [ -n "$os_version" ] && [ -n "$os_url" ] || { echo "OS の引数が足りません" >&2; exit 2; }
fi
[ -n "$client_deb$os_bundle" ] || { echo "Client か OS のどちらかは指定してください" >&2; exit 2; }
[ -z "$merge_from" ] || [ -f "$merge_from" ] || { echo "$merge_from がありません" >&2; exit 2; }
mkdir -p "$out"
asset() { # ファイル 版 URL 説明 [最低の OS]  → JSON の 1 行
  python3 - "$@" <<'PY'
import hashlib, json, os, sys
path, version, url, notes = sys.argv[1:5]
min_os = sys.argv[5] if len(sys.argv) > 5 else ""
data = open(path, "rb").read()
a = {"version": version, "url": url, "sha256": hashlib.sha256(data).hexdigest(), "size": len(data), "notes": notes}
if min_os:
    a["min_os"] = min_os
print(json.dumps(a, ensure_ascii=False))
PY
}
client_json="" client_arm64_json="" os_json=""
[ -z "$client_deb" ] || client_json=$(asset "$client_deb" "$client_version" "$client_url" "$notes" "$min_os")
[ -z "$client_arm64_deb" ] || client_arm64_json=$(asset "$client_arm64_deb" "$client_version" "$client_arm64_url" "$notes" "$min_os")
[ -z "$os_bundle" ] || os_json=$(asset "$os_bundle" "$os_version" "$os_url" "$os_notes")
python3 - "$out/update-manifest.json" "$merge_from" "$client_json" "$os_json" "$client_arm64_json" <<'PY'
import json, sys, datetime
path, merge_from, client, os_, client_arm64 = sys.argv[1:6]
manifest = {"format": 1, "channel": "stable"}
if merge_from:
    previous = json.load(open(merge_from, encoding="utf-8"))
    for key in ("client", "client_arm64", "os"):
        if key in previous:
            manifest[key] = previous[key]
if client:
    manifest["client"] = json.loads(client)
if client_arm64:
    manifest["client_arm64"] = json.loads(client_arm64)
if os_:
    manifest["os"] = json.loads(os_)
manifest["issued_at"] = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
open(path, "w", encoding="utf-8").write(json.dumps(manifest, ensure_ascii=False, indent=2, sort_keys=True) + "\n")
PY
openssl pkeyutl -sign -inkey "$key" -rawin -in "$out/update-manifest.json" | base64 -w0 >"$out/update-manifest.json.sig"
# 公開鍵で確かめ直してから出す（鍵の取り違えを配る前に見つける）
"$(dirname "$0")/verify.sh" "$out/update-manifest.json" "$out/update-manifest.json.sig" <(openssl pkey -in "$key" -pubout)
echo "作りました: $out/update-manifest.json"
