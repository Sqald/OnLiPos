#!/bin/bash
# Client だけの更新で、起動する Client を選ぶ仕組み（rootfs/usr/lib/onliposos/client-select）の試験。
# 実機・ISO は要らない（dpkg の版の比較だけ使う）。
#   OS/test/client-select-test.sh
set -u
here=$(cd "$(dirname "$0")" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin"
# systemd-cat の代わり（記録は捨てる）
printf '#!/bin/sh\ncat >/dev/null\n' >"$tmp/bin/systemd-cat"
chmod +x "$tmp/bin/systemd-cat"
export PATH="$tmp/bin:$PATH"

export ONLIPOS_APP_DIR="$tmp/app" ONLIPOS_BUILTIN=/usr/bin/onlipos ONLIPOS_BUILTIN_VERSION=1.3.3+10
unset ONLIPOSOS_MODE
# shellcheck source=/dev/null
. "$here/../rootfs/usr/lib/onliposos/client-select"

fails=0
check() { # 名前 期待 実際
  if [ "$2" = "$3" ]; then echo "ok  $1"; else echo "NG  $1（期待: $2 / 実際: $3）"; fails=$((fails + 1)); fi
}
install_current() { # 版
  rm -rf "$ONLIPOS_APP_DIR/versions" "$ONLIPOS_APP_DIR/current"
  mkdir -p "$ONLIPOS_APP_DIR/versions/$1"
  printf '#!/bin/sh\n' >"$ONLIPOS_APP_DIR/versions/$1/onlipos"
  chmod +x "$ONLIPOS_APP_DIR/versions/$1/onlipos"
  echo "$1" >"$ONLIPOS_APP_DIR/versions/$1/VERSION"
  ln -s "versions/$1" "$ONLIPOS_APP_DIR/current"
}
cur="$ONLIPOS_APP_DIR/current/onlipos"

check "更新がなければ OS の版" /usr/bin/onlipos "$(client_pick)"
install_current 1.3.4
check "OS の版より新しければ更新した版" "$cur" "$(client_pick)"
install_current 1.3.3
check "同じ版なら OS の版（ビルド番号は見ない）" /usr/bin/onlipos "$(client_pick)"
install_current 1.2.9
check "OS の版より古ければ OS の版（OS を新しくした後）" /usr/bin/onlipos "$(client_pick)"
install_current 1.10.0
check "版は数字として比べる（1.10.0 > 1.3.3）" "$cur" "$(client_pick)"
ONLIPOSOS_MODE=install check "インストーラーはいつも OS の版" /usr/bin/onlipos "$(ONLIPOSOS_MODE=install client_pick)"
echo '../../etc;rm' >"$ONLIPOS_APP_DIR/versions/1.10.0/VERSION"
check "版の書き方がおかしければ OS の版" /usr/bin/onlipos "$(client_pick)"
echo 1.10.0 >"$ONLIPOS_APP_DIR/versions/1.10.0/VERSION"
rm "$ONLIPOS_APP_DIR/versions/1.10.0/onlipos"
check "実行ファイルがなければ OS の版" /usr/bin/onlipos "$(client_pick)"

# 異常終了が続いた版は使わない
install_current 1.4.0
client_note_exit 139 2 "$cur"; client_note_exit 139 2 "$cur"
check "2 回では、まだ使う" "$cur" "$(client_pick)"
client_note_exit 139 2 "$cur"
check "3 回続けて異常終了したら OS の版へ戻す" /usr/bin/onlipos "$(client_pick)"
check "使わない版に印が付く" 1 "$([ -e "$ONLIPOS_APP_DIR/bad/1.4.0" ] && echo 1 || echo 0)"
install_current 1.4.1
check "別の版を入れれば使える" "$cur" "$(client_pick)"
client_note_exit 1 5 "$cur"; client_note_exit 1 5 "$cur"; client_note_exit 1 120 "$cur"; client_note_exit 1 5 "$cur"
check "長く動いたあとの異常終了は数え直し（2 回だけ）" "$cur" "$(client_pick)"
client_note_exit 1 5 "$cur"; client_note_exit 0 3 "$cur"; client_note_exit 1 5 "$cur"; client_note_exit 1 5 "$cur"
check "正常な終了（更新後の再起動など）で数え直す" "$cur" "$(client_pick)"
client_note_exit 139 1 /usr/bin/onlipos; client_note_exit 139 1 /usr/bin/onlipos; client_note_exit 139 1 /usr/bin/onlipos
check "OS の版の異常終了は数えない" "$cur" "$(client_pick)"

[ "$fails" -eq 0 ] && echo "全部通りました" || { echo "失敗 $fails 件"; exit 1; }
