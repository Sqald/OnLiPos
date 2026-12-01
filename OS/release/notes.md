OnLiPos の POS アプリ（Client @CLIENT_VERSION@）だけが動く、レジ専用の OS です（Debian 13 ベース）。

## 使い方

1. `onliposos-@VERSION@-amd64.iso` をダウンロードし、`.sha256` で中身を確かめる（`sha256sum -c onliposos-@VERSION@-amd64.iso.sha256`）
2. balenaEtcher か Rufus（DD モード）で USB メモリに書く（USB メモリはモニターや USB ハブではなく PC 本体に挿す）
3. レジ端末を USB メモリから起動し、メニューを選ぶ
   - **Try OnLiPosOS**: 端末のディスクを変えずに試す（電源を切ると設定は消える）
   - **Try OnLiPosOS (save to USB)**: USB メモリの空き（1GB 以上）に端末の登録や未送信の会計を保存して使う
   - **Install OnLiPosOS**: 端末のディスクに入れる（ディスクの中身は消える。2台選ぶとミラー）

## 必要なもの

- 64bit（x86_64）の PC。UEFI と旧式の BIOS のどちらでも起動できる
- メモリ 4GB 以上をおすすめ、インストール先のディスク 8GB 以上
- TPM 2.0 があれば、インストールしたディスクを暗号化して TPM で自動で開く（開けないときはインストール時に表示した回復キーを入力。TPM がない機種は暗号化しない）
- ネットワーク: 有線（DHCP / 固定 IP）か Wi-Fi。起動後の「ネットワークの設定」で変えられる

## ファイル

- `onliposos-*.iso`: 起動用のイメージ
- `*.packages.txt`: 入っている Debian のパッケージと版
- `*-sources.tar.partNN`: 中のパッケージのソースコード一式（つなげて展開: `cat *-sources.tar.part* | tar -xf -`）
- `*.SOURCES.txt`: ライセンスとソースコードの説明

## お店に置くとき

- インストールしたあとは、PC の BIOS（UEFI）の設定にパスワードを付け、USB メモリからの起動を止めてください（起動メニューの編集はパスワードで閉じてありますが、別の USB から起動されるとディスクの暗号を開けてしまうことがあります）
