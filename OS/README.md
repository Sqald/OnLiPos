# OnLiPosOS

電源を入れると OnLiPos Client だけが全画面で立ち上がる、レジ専用の Linux です（Debian 13 ベース）。x86_64 の PC・arm64 の UEFI 機・Raspberry Pi（4 / 5）で動きます。
PC 用は、1つの ISO を USB メモリに書くと、お試し起動（Live）とインストールの両方ができます。

## 使い方

1. `onliposos-<版>-amd64.iso`（arm64 の UEFI 機は `onliposos-<版>-arm64.iso`）を、balenaEtcher や Rufus（DD モード）で USB メモリに書く
   - 版を付けて配ったもの: Public の Releases（`onliposos-v<版>`、ソースコード一式つき）
   - 開発中の最新: Public の Releases の「onliposos-latest」（開発版。main を更新するたびに、試験に通ったものへソースコード一式と一緒に置き直す）
2. PC を USB メモリから起動し、メニューを選ぶ
   - **Try OnLiPosOS**: 入れずに試す。端末の登録などはメモリにだけ持ち、再起動すると消える（画面下に「お試し中」）。起動時に OS をメモリへ写す（`toram`）ので、起動後は USB メモリを読まない（メモリが足りない PC では USB から動く）
   - **Try OnLiPosOS (save to USB)**: USB メモリだけで動かし、端末の登録や未送信の会計を USB に残す。初回に USB の空き（1 GB 以上）へ保存用の領域（`onliposos-data`、live-boot の persistence）を作って再起動する。保存用の領域は暗号化しない（端末の秘密の情報の鍵だけは USB の中の鍵で暗号化）。ISO を書き直すと消える
   - **Install OnLiPosOS**: 内蔵ディスクへ入れる（ディスクの中身はすべて消える）。Client のインストール画面を指で操作する。ディスクごとにいまの中身（Windows など）を表示する。2台選ぶとミラー（RAID1）にでき、片方が壊れても起動する
   - **キーボードもタッチもない PC**: GRUB はタッチを読めない。保存用の領域（`onliposos-data`）がある USB なら、`grub.cfg` が自分で「save to USB」を選び、3 秒で起動する（なければ、いままでどおり「Try」を 10 秒待つ）。最初の 1 回だけは、キーボードかタッチのある PC で「save to USB」を選んで領域を作る。保存なしの「Try」にしたいときは、起動の 3 秒の間に別の項目を選ぶ
   - **Try OnLiPosOS (safe graphics)**: 画面が映らないとき
   - **Try OnLiPosOS (debug)**: 調べるための起動。起動の文字を出し、起動から2分は5秒ごと・そのあとは20秒ごとと電源を切るときに記録を USB メモリの小さい領域（`ONLIPOS-LOG`、FAT。OS の入った大きい方ではない）の `onliposos-log/` に書く。`Ctrl+Alt+F8` でカーネルのメッセージ、`Ctrl+Alt+F9` で管理者のシェル（パスワードなし）
3. インストール後は、電源を入れると起動ロゴのあと Client が立ち上がる。精算が終わったら「電源を切る」

## ゼロタッチ（設定ファイルで自動設定）

ISO を USB メモリに書くと、Windows・Mac・Linux のどれでも **「ONLIPOS-CFG」** というドライブが見えます（ISO の中に入れてある 16MB の FAT の領域。USB を自分で分ける必要はありません）。
管理画面の「ゼロタッチ設定ファイル」で作った `onlipos-provision.json` をそこへコピーして起動すると、次を自動で行います。

- 起動メニュー（`grub.cfg`）がファイルを見つけ、「OnLiPosOS zero-touch setup」を 3 秒で選ぶ（`onliposos.mode=ztp`、`toram`）
- `onliposos-provision.service`（`usr/lib/onliposos/provision`）がファイルを `/run/onliposos/provision.json`（root:pos 0640）に写し、ファイルの `os.mode` で起動の仕方を決める
  - `install`: インストーラー。（複数台のファイルなら端末IDを入力して）入れるディスクを確かめるだけの画面になる（ディスクが複数あれば名前と容量から選ぶ。空でないディスクはもう一度確かめる。「詳しく設定する」でふつうの画面＝ミラーなども使える）。その端末の分だけの設定ファイルを `onliposos-install run <disk> --provision <file>` で入れた OS の `/var/lib/onliposos/client/provision.json` に渡し、最初の起動で Client が使う（登録できたら消す）
  - `persistent`: 保存用の領域を作って再起動し（`persist-setup`）、保存ありで起動して Client が使う
  - なし: お試し起動（お試し起動では登録コードを使わない。再起動すると登録が消えるため）
- Client（`lib/os/ztp/`）が Wi-Fi（WPA2 / 802.1X）・有線の 802.1X・固定 IP を `nmcli` で設定し、サーバーにつながるのを待って、使い捨ての登録コードで登録する（`POST /api/v1/pos_devices/enroll`）。つなげないときは理由を出し、やり直し・ネットワークの設定・手動の初期設定を選べる
- 複数台のファイルは、端末IDを入力してその端末として設定する。USB メモリのファイルは消さないので、同じ USB で何台でも設定できる（登録コードは端末ごとに 1 回だけ）
- Raspberry Pi は SD カードの `ONLIPOS-FW`（`/boot/firmware`）に置く
- ブラウザーが名前を変えたもの（`onlipos-provision (1).json` など）も Linux 側は読む（起動メニューが自分で選ぶのは、GRUB が名前の一部で探せるときだけ）
- ISO 本体の領域は GPT の種類を「Linux のファイルシステム」にしてある（Windows がドライブとして出してフォーマットを勧めないように）。EFI の領域は Windows に出ない

## Raspberry Pi（SD カードに直接書く）

`onliposos-<版>-raspberrypi-arm64.img.xz` を Raspberry Pi Imager（「カスタムイメージ」）か balenaEtcher で SD カードに書き、Raspberry Pi 4 / 5 に挿して電源を入れるだけです（展開は不要）。
お試し起動・インストーラーはなく、書いたものがそのままインストール済みの OnLiPosOS として動きます（ほかのバージョンと同じ Release に置いています）。

- 初回の起動で、ルートの領域を SD カードいっぱいまで広げます（`usr/lib/onliposos/growroot`、少し時間がかかります）
- 起動は Raspberry Pi のファームウェア（Debian の `raspi-firmware`）→ カーネル。GRUB・UEFI は使いません。`/boot/firmware`（FAT32、ラベル `ONLIPOS-FW`）にファームウェア・カーネル・initramfs・`config.txt`・`cmdline.txt` があります。`config.txt` に足したい設定は SD の FAT の `config.txt` を直接書き換えるのではなく、`/etc/default/raspi-firmware-custom`（ルートの中）に書きます（カーネルが新しくなるたびに作り直されるため）
- TPM がないので、ディスクは暗号化しません。端末の秘密の情報は、この SD にだけある鍵で暗号化して持ちます（SD を別の Raspberry Pi に挿し替えても読めます）
- SD カードは 16GB 以上をおすすめします（イメージ自体は約 3GB）。電源を切るときは Client の「電源を切る」を使ってください
- 画面は HDMI（2 画面まで）。画面・USB・Wi-Fi の動作は実機で確かめていません（CI は QEMU の arm64 で、カーネルと initramfs からの起動までを試験します）

## しくみ

| 部分 | 内容 |
| --- | --- |
| 自動ログイン | `onliposos-kiosk.service` が `pos` ユーザー（管理者権限なし）で sway を tty1 に起動。ログイン画面・デスクトップはない |
| 画面 | sway（Wayland）。窓の大きさは sway が決める（Client は OnLiPosOS では窓の大きさを変えない）。`/usr/lib/onliposos/keep-fullscreen` が、窓が全画面でなくなったらすぐ全画面に戻し、そのときの画面・窓の大きさを記録に残す（`journalctl -t onliposos-screen`。保存ありの USB なら次の起動でも読める）。起動ロゴのあと Client が最初に描くまでの間は壁紙（`/usr/share/onliposos/starting.png`）の「起動しています…」が見え、起動の初め（toram）に OS をメモリへ写している間は、ロゴの下に写した量と経った時間が出る（initramfs の `onliposos-progress`）。`/usr/lib/onliposos/displays` がレジの画面（作業領域 1）と客用表示の画面（作業領域 2、`OnLiPos 客用表示`）を決める。レジの画面は Client の設定「レジと客用表示の画面を入れ替える」で選び、`/var/lib/onliposos/client/display.conf` に覚える |
| 起動ロゴ | Plymouth のテーマ `onliposos`（`rootfs/usr/share/plymouth/themes/onliposos`）。USB 起動メニューは GRUB のテーマ（`iso/boot/grub/theme`） |
| 端末の秘密の情報 | キーリングは使わない。初回起動で作った鍵を TPM に封印（`systemd-creds`、`/etc/credstore.encrypted/onlipos-store-key`）し、Client は `$CREDENTIALS_DIRECTORY` の鍵で `/var/lib/onliposos/client/secure-store` を暗号化する（Client の `lib/storage/secure_store.dart`） |
| ディスク | GPT: BIOS 起動 / EFI / `/boot`（ext4）/ LUKS2 + btrfs（`@` = `/`、`@data` = `/var/lib/onliposos`）。TPM があれば clevis で自動で開く（PCR 7）。開けないときは、インストール時に表示した回復キーを入力する。TPM がない機種は暗号化しない。ミラーは両方のディスクを同じに分け、`/boot` は mdadm RAID1、データは btrfs RAID1（`degraded` 付きで、片方が無くても起動する）、EFI は両方に入れる |
| 起動メニュー | インストールした OS の GRUB は、編集（`e`）とコマンド行（`c`）を、インストール時に端末ごとの乱数で作った誰も知らないパスワードで閉じる（`/etc/grub.d/01_onliposos-lock`、ふつうの起動は `--unrestricted` でそのまま通す）。起動オプションを書き換えて（`init=/bin/sh` など）、TPM が開けたディスクの管理者シェルを取られないようにするため。TPM は PCR 7（Secure Boot の状態と署名の鍵）だけを見るので、同じ Debian の署名の別の OS を USB から起動されると開けてしまう。お店に置く端末は、BIOS（UEFI）の設定にパスワードを付け、USB からの起動を止めておく |
| 電源 | Client（`pos`）に許すのは電源・再起動・ネットワーク設定だけ（polkit） |
| ネットワークの設定 | Client の初期設定・設定の画面の「ネットワークの設定」（`lib/os/network_view.dart`）。Wi-Fi の一覧から選んでつなぐ・有線 LAN の DHCP / 固定 IP。Client が `nmcli` で NetworkManager を操作する（polkit で pos に許してある）。お試し起動では再起動すると消える |
| 通信 | 外から入る通信はすべて拒否（nftables） |
| インストール | 画面は Client（`ONLIPOSOS_MODE=install` で `lib/os/installer_view.dart`）。書き込みは `/usr/sbin/onliposos-install`（`info` でディスクと TPM の一覧、`run <disk>` で書き込み、進み具合を `STEP` / `RECOVERY` / `DONE` / `ERROR` の行で返す）を USB 起動のときだけ許した sudo で呼ぶ。記録は `/var/log/onliposos-install.log` |
| 文字の入力 | 画面キーボードは Client の中にあり、入力欄の ⌨ ボタンで出す（英字・記号・かな。指で触れただけでは出さない）。つないだキーボードの日本語入力は fcitx5 + mozc（「半角/全角」で切り替え、設定は `/etc/xdg/fcitx5/profile`） |
| カメラ | 返品・領収書のレシート QR を USB カメラなど（Linux の V4L2 で見えるもの）で読める（OnLiPosOS だけ）。Client が `gst-launch-1.0` で映像を RGBA の1コマずつ受け取り、zxing2 で読む（`lib/scan/`）。カメラは画面のプルダウンで選ぶ。Intel の IPU6 などでつながる内蔵カメラは、まだ使えないことが多い |
| USB メモリ | USB メモリはモニターや USB ハブではなく、PC 本体に直接挿す（モニターのハブは画面の切り替えでつなぎ直され、そのとき USB メモリも外れる）。USB から OS を読んでいるのにハブの先にあると、`/usr/lib/onliposos/usb-check` が見つけて Client の画面の下で知らせる（起動は止めない） |
| 抜け道 | 画面切り替え（Ctrl+Alt+F1〜）を止め、文字のログイン画面を出さない |

## 作る

```bash
# Client の .deb（Linux 版をビルドしてから）
OS/client-deb/build-deb.sh Client/onlipos/build/linux/x64/release/bundle 1.2.0 dist/onlipos-client.deb
# ISO（Debian 13 のコンテナで root として。arm64 は arm64 の機械で --arch arm64）
docker run --rm --privileged -v "$PWD:/src" debian:trixie \
  bash /src/OS/build.sh --client-deb /src/dist/onlipos-client.deb --out /src/out
# Raspberry Pi の SD イメージ（arm64 の機械。Client の .deb も arm64 版: build-deb.sh の最後に arm64 を付ける）
docker run --rm --privileged -v "$PWD:/src" debian:trixie \
  bash /src/OS/build-rpi.sh --client-deb /src/dist/onlipos-client-arm64.deb --out /src/out
# arm64 の ISO は ARCH=arm64 を付けて試す
ARCH=arm64 OS/test/qemu-test.sh out/onliposos-*-arm64.iso screenshots
# Raspberry Pi のイメージ（中身の検査と、QEMU の arm64 での起動・ルートの領域の拡張）
OS/test/qemu-rpi-test.sh out/onliposos-*-raspberrypi-arm64.img.xz screenshots
# QEMU で試す（お試し起動 → 自動インストール → ディスクから起動 → ミラー → 保存ありの USB 起動。画面を保存する）
OS/test/qemu-test.sh out/onliposos-*.iso screenshots
```

起動ロゴの画像は `python3 OS/artwork/make-artwork.py` で `Logo/` から作り直せます。

## ライセンスと配るとき

- OnLiPos Client と `OS/` 以下は MIT License（リポジトリ直下の `LICENSE`）。Debian のパッケージはそれぞれのライセンスで、イメージの中に `/usr/share/doc/<パッケージ名>/copyright` を残しています。Client の画面では「設定 > ライセンス」で見られます。
- ビルドすると ISO の横に `onliposos-<版>-<amd64 / arm64 / raspberrypi-arm64>.packages.txt`（入っているパッケージ・ソースパッケージと版）と `SOURCES.txt`（ソースの入手方法）ができます。同じものが ISO の中にも入ります。
- GPL のソフト（Linux、GRUB など）が入っているので、**ISO を公開するときは同じ場所にソースコード一式も置いてください**。`onliposos-v<版>` のタグを付けて push すると、`.github/workflows/onliposos-release.yml` が ISO を作って試験し、ISO（x86_64・arm64）・Raspberry Pi のイメージと、ソースコード一式（全部の分をまとめて 2GB ずつに分けた tar）を同じ名前の Release に置きます。`OS/fetch-sources.sh out/onliposos-<版>-amd64.packages.txt sources/` で snapshot.debian.org から、その版のソースパッケージを取れます。
- 名前・ロゴは OnLiPosOS のもので、Debian のロゴは使いません（「Debian ベース」と書くのは問題ありません）。

## 更新

### Client だけの更新（インストール済み・USB に保存あり）

Client の「設定 > ソフトウェアの更新」で、新しい Client を入れられる。端末の登録・未送信の会計・設定は消えない。

- **置き場所**: OS の中（`/opt/onlipos`）は書き換えず、データの領域の `$ONLIPOSOS_DATA_DIR/app/versions/<版>/` に置く。
  データの領域は、インストール済みでは OS とは別の btrfs サブボリューム（`@data`）、USB に保存ありでは USB の保存用の領域
  （`onliposos-data`）なので、**ISO を書き直さなくても、保存したデータを壊さずに Client の版だけを変えられる**。
  お試し起動（保存なし）は、再起動すると消えるので更新を出さない
- **安全**: 配布元（既定は Public の Releases の `onliposos-update`）の案内に付いた Ed25519 の署名を、Client に埋め込んだ公開鍵で確かめる。
  案内に書かれた SHA-256・大きさと合わないファイル、古い案内の使い回し、署名の鍵が未設定のときは取り込まない（`lib/os/update/`）
- **切り替え**: `app/current` と `app/previous` のリンクを付け替えるだけ（途中で電源が切れても、古い版か新しい版のどちらかで起動する）。
  Client を終了すると、`start-client` が選び直して立ち上げる。新しい版は 1 つ前の版と合わせて 2 つだけ残す
- **選び方**（`/usr/lib/onliposos/client-select`）: OS に入っている版より新しいときだけ更新した版を使う
  （OS を新しくして、そちらが新しければ OS の版）。更新した版が、起動して 30 秒もたたずに異常終了することが 3 回続いたら、
  `app/bad/<版>` の印を付けて OS の版へ戻す。画面の「戻す」でも、前の版・OS の版に戻せる。インストーラーはいつも OS の版
- **配る手順・署名の鍵**: `OS/update/README.md`

### OS 自体の更新（インストール済み・USB に保存あり）

同じ「設定 > ソフトウェアの更新」で、OnLiPosOS の設定ファイルとスクリプト（sway の設定・起動のスクリプト・nftables・polkit・
Plymouth のテーマ・インストーラーなど）を新しい版にできる。**Debian のパッケージ（カーネル・GRUB・ライブラリ）は含まない**
（起動できなくなる危険があり、巻き戻しの検証もできないので、いまは新しい ISO で入れ直す）。

- **しくみ**: Client が署名つきの案内に従って更新の一式（`onliposos-os_<版>.tar.zst`）と署名をダウンロードし、root で動く
  `/usr/sbin/onliposos-os-update`（sudoers が、決まった呼び方だけを `pos` に許す）に渡す。**root 側がもう一度、署名・中身・版を検査する**
  - 署名: Ed25519。公開鍵は ISO に入れた `/usr/share/onliposos/update-key.pem`（鍵が空の ISO では、更新を断る）
  - 触れる場所は決まっている（`ALLOWED`）。`sudoers.d`・`passwd`・Live の印・ホスト名は入れられない。通常のファイルだけで、setuid・全員が書ける権限・リンクは不可。スクリプトは文法を、nftables は `nft -c` で確かめてから置く
  - 版は、いまより新しいものだけ（古い一式の使い回しを断る）
- **戻す**: 取り込む前に、置き換えるファイルを `/var/lib/onliposos/os-update/rollback` に保存する。
  取り込んだあと、再起動して Client が立ち上がって 30 秒たつと、Client が確認を伝えて確定する。**確認を伝えないまま次の起動になったら**
  （新しい設定で立ち上がらなかった）、`onliposos-os-update-guard.service` が元に戻して再起動する。画面の「OS を前の版に戻す」でも戻せる
- **USB に保存あり**: 保存用の領域に入るので、USB の中の保存データは消えず、ISO を書き直すまで残る。お試し起動（保存なし）は出さない
- **この機能が入る前にインストールした端末**には、`onliposos-os-update` がないので、OS の更新は使えない（新しい ISO で入れ直す。Client だけの更新は使える）
- **配る手順・署名の鍵**: `OS/update/README.md`

## まだないもの

- Debian のパッケージの更新（`apt`）。GRUB・カーネルを入れ替えても起動できることと、巻き戻し（btrfs スナップショットなど）を検証してから
- インストール済みの PC に、設定ファイルの入った USB を挿して登録すること（いまはインストール・USB 起動・Raspberry Pi の SD だけ）
- TPM の回復キーをサーバーに預けること（保留）
