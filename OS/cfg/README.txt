OnLiPosOS 設定ファイルの置き場所（ONLIPOS-CFG）
================================================

ここに OnLiPos の管理画面「ゼロタッチ設定ファイル」で作ったファイル
「onlipos-provision.json」をコピーしてください（ファイル名は変えないでください）。

この USB メモリから起動すると、ファイルの内容に合わせて自動で
  ・ネットワーク（Wi-Fi・固定 IP）の設定
  ・端末の登録（企業・店舗・端末）
  ・インストール、または USB メモリに保存して起動
を行います。インストールのときは、入れるディスクの確認だけを画面で行います。
複数の端末を入れたファイルは、起動したあとに端末IDを入力します。

ファイルには Wi-Fi のパスワードと端末の登録コードが入っています。
設定が終わったら消すか、USB メモリを大切に保管してください。
登録コードは端末ごとに1回だけ使え、有効期限を過ぎると使えません。


OnLiPosOS setup file (ONLIPOS-CFG)
==================================

Copy "onlipos-provision.json" created in the OnLiPos dashboard
("ゼロタッチ設定ファイル") here, without renaming it. Booting from this USB
stick then sets up the network, registers the terminal, and installs
OnLiPosOS (or runs it from the USB stick with saving) automatically.
