OnLiPos の POS アプリ（Client @CLIENT_VERSION@）だけが動く、レジ専用の OS です（Debian 13 ベース）。

## 使い方

### PC（x86_64）・arm64 の UEFI 機: USB メモリから

1. `onliposos-@VERSION@-amd64.iso`（arm64 の UEFI 機は `onliposos-@VERSION@-arm64.iso`）をダウンロードし、`.sha256` で中身を確かめる（`sha256sum -c onliposos-@VERSION@-amd64.iso.sha256`）
2. balenaEtcher か Rufus（DD モード）で USB メモリに書く（USB メモリはモニターや USB ハブではなく PC 本体に挿す）
3. レジ端末を USB メモリから起動し、メニューを選ぶ
   - **Try OnLiPosOS**: 端末のディスクを変えずに試す（電源を切ると設定は消える）
   - **Try OnLiPosOS (save to USB)**: USB メモリの空き（1GB 以上）に端末の登録や未送信の会計を保存して使う
   - **Install OnLiPosOS**: 端末のディスクに入れる（ディスクの中身は消える。2台選ぶとミラー）

### Raspberry Pi 4 / 5: SD カードに直接

1. `onliposos-@VERSION@-raspberrypi-arm64.img.xz` をダウンロードし、`.sha256` で中身を確かめる
2. Raspberry Pi Imager（「カスタムイメージ」）か balenaEtcher で SD カードに書く（展開は不要）
3. SD カードを挿して電源を入れる。お試し起動・インストールはなく、そのままインストール済みの OnLiPosOS として動く。初回は SD いっぱいまで領域を広げるので少し時間がかかる。TPM がないのでディスクは暗号化しない（SD は 16GB 以上をおすすめ）

### ゼロタッチ（設定ファイルで自動設定）

ISO を書いた USB メモリには「ONLIPOS-CFG」というドライブが見えます（Windows・Mac・Linux で開けます。Raspberry Pi は SD カードの「ONLIPOS-FW」）。
OnLiPos の管理画面「ゼロタッチ設定ファイル」で作った `onlipos-provision.json` を置いて起動すると、ネットワーク（Wi-Fi・固定 IP）の設定と端末の登録を自動で行い、インストール（ディスクの確認だけ）または USB に保存して起動します。複数台のファイルは、起動後に端末IDを入力します。

## 必要なもの

- 64bit（x86_64）の PC。UEFI と旧式の BIOS のどちらでも起動できる。arm64 の ISO は UEFI の機械だけ
- メモリ 4GB 以上をおすすめ、インストール先のディスク 8GB 以上
- TPM 2.0 があれば、インストールしたディスクを暗号化して TPM で自動で開く（開けないときはインストール時に表示した回復キーを入力。TPM がない機種は暗号化しない）
- ネットワーク: 有線（DHCP / 固定 IP）か Wi-Fi。起動後の「ネットワークの設定」で変えられる

## ファイル

- `onliposos-*-amd64.iso` / `onliposos-*-arm64.iso`: USB 起動用のイメージ
- `onliposos-*-raspberrypi-arm64.img.xz`: Raspberry Pi の SD カードに書くイメージ
- `*.packages.txt`: 入っている Debian のパッケージと版
- `*-sources.tar.partNN`: 中のパッケージのソースコード一式（すべての種類の分。つなげて展開: `cat *-sources.tar.part* | tar -xf -`）
- `*.SOURCES.txt`: ライセンスとソースコードの説明

## お店に置くとき

- インストールしたあとは、PC の BIOS（UEFI）の設定にパスワードを付け、USB メモリからの起動を止めてください（起動メニューの編集はパスワードで閉じてありますが、別の USB から起動されるとディスクの暗号を開けてしまうことがあります）
