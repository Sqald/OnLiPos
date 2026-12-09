#!/bin/bash
# CI（Releases に置くとき）用: ビルドの出力（<dir>/*.packages.txt）に書かれたパッケージのソースコード一式を
# Debian 13 のコンテナで集め、2GB 未満ずつに分けた tar（<dir>/onliposos-<版>-sources.tar.partNN）にする。
# x86_64・arm64 の ISO と Raspberry Pi のイメージの一覧（*.packages.txt）が複数あるときは、まとめて 1 組にする
# （同じソースは 1 度だけ取る）。
#   OS/release/fetch-sources-into.sh <ISO などの出力のディレクトリ>
set -euo pipefail
out=$1
lists=("$out"/*.packages.txt)
version=$(cat OS/VERSION)
docker run --rm -v "$PWD:/src" -w /src debian:trixie bash -c '
  set -e
  sed -i "s/^Types: deb$/Types: deb deb-src/" /etc/apt/sources.list.d/debian.sources
  apt-get update -q
  apt-get install -y -q --no-install-recommends curl jq dpkg-dev ca-certificates >/dev/null
  owner=$1; shift
  for list in "$@"; do OS/fetch-sources.sh "$list" /src/sources; done
  chown -R "$owner" /src/sources
' _ "$(id -u):$(id -g)" "${lists[@]}"
name=onliposos-$version
tar -cf - -C sources . | split -b 1900M -d -a 2 - "$out/$name-sources.tar.part"
rm -rf sources
ls -lh "$out"
