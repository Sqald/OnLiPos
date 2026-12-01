#!/bin/bash
# CI（Releases に置くとき）用: ビルドの出力（<dir>/*.packages.txt）に書かれたパッケージのソースコード一式を
# Debian 13 のコンテナで集め、2GB 未満ずつに分けた tar（<dir>/<名前>-sources.tar.partNN）にする。
#   OS/release/fetch-sources-into.sh <ISO などの出力のディレクトリ>
set -euo pipefail
out=$1
list=$(ls "$out"/*.packages.txt)
docker run --rm -v "$PWD:/src" -w /src debian:trixie bash -c '
  set -e
  sed -i "s/^Types: deb$/Types: deb deb-src/" /etc/apt/sources.list.d/debian.sources
  apt-get update -q
  apt-get install -y -q --no-install-recommends curl jq dpkg-dev ca-certificates >/dev/null
  OS/fetch-sources.sh "$1" /src/sources
  chown -R "$2" /src/sources
' _ "$list" "$(id -u):$(id -g)"
name=$(basename "$list" .packages.txt)
tar -cf - -C sources . | split -b 1900M -d -a 2 - "$out/$name-sources.tar.part"
rm -rf sources
ls -lh "$out"
