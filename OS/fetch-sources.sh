#!/bin/bash
# OnLiPosOS の ISO に入っている Debian のパッケージのソースコードをまとめて取る。
#   OS/fetch-sources.sh <packages.txt> <保存先のディレクトリ>
# packages.txt は ISO の中か、ビルドの出力（onliposos-<版>-amd64.packages.txt）にある。
# 版の決まったソースパッケージ（.dsc と元のファイル）を取る。
#  1. apt が使え、deb-src が設定してあれば（Debian 13 のコンテナなど）、Debian の公式のサーバーから（速い）
#  2. なければ snapshot.debian.org から（古い版もある）
set -euo pipefail
list=$1 dest=$2
command -v curl >/dev/null && command -v jq >/dev/null || { echo "curl と jq が必要です" >&2; exit 2; }
mkdir -p "$dest"
dest=$(cd "$dest" && pwd)
api=https://snapshot.debian.org
use_apt=false
if command -v apt-get >/dev/null && grep -rqs '^deb-src\|^Types:.*deb-src' /etc/apt/sources.list /etc/apt/sources.list.d/; then
  use_apt=true
fi

failed=0
while IFS=$'\t' read -r src ver; do
  dir="$dest/$src/$ver"
  if [ -f "$dir/.done" ]; then continue; fi
  echo "== $src $ver"
  mkdir -p "$dir"
  if $use_apt && (cd "$dir" && apt-get source --download-only -qq "$src=$ver" >/dev/null 2>&1); then
    touch "$dir/.done"; continue
  fi
  if ! json=$(curl -fsS "$api/mr/package/$(jq -rn --arg s "$src" '$s|@uri')/$(jq -rn --arg v "$ver" '$v|@uri')/srcfiles?fileinfo=1"); then
    echo "見つかりません: $src $ver" >&2; failed=$((failed + 1)); continue
  fi
  ok=1
  while IFS=$'\t' read -r hash name; do
    curl -fsS -o "$dir/$name" "$api/file/$hash" || ok=0
  done < <(jq -r '.result[].hash as $h | [$h, .fileinfo[$h][0].name] | @tsv' <<<"$json")
  if [ "$ok" = 1 ]; then touch "$dir/.done"; else failed=$((failed + 1)); fi
done < <(grep -v '^#' "$list" | awk -F'\t' 'NF >= 4 { print $3 "\t" $4 }' | sort -u \
  | grep -v '^onlipos-client'$'\t')  # OnLiPos Client は Debian のものではない（ソースは OnLiPos のリポジトリ）

if [ "$failed" -gt 0 ]; then
  echo "$failed 件のソースを取れませんでした（もう一度実行すると続きから取ります）" >&2
  exit 1
fi
echo "すべて取りました: $dest"
