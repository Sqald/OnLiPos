# OnLiPosOS の更新（配る側の手順）

端末側のしくみは `OS/README.md` の「更新」を参照。ここは、更新を配る人が最初にやることと、配るたびの手順。

## 最初に 1 回: 署名の鍵を作る

更新の案内（`update-manifest.json`）は、配る人の秘密鍵（Ed25519）で署名する。端末の Client は埋め込んだ公開鍵で確かめ、
**署名が合わない更新は取り込まない**（鍵を設定する前の Client は、更新を全部断る）。

```bash
OS/update/gen-key.sh ~/onlipos-update-key.pem     # 手元で。リポジトリの外に作る
```

1. 表示された公開鍵の 1 行を、次の 2 か所に同じ値で書いて commit する
   - `OS/update/update-public-key.txt`
   - `Client/onlipos/lib/os/update/update_manifest.dart` の `UpdateKeys.official`
   （test が 2 か所の一致を確かめる）
2. 秘密鍵（`~/onlipos-update-key.pem` の中身）を、GitHub の Public リポジトリの Settings > Secrets and variables > Actions に
   **`ONLIPOS_UPDATE_SIGNING_KEY`** として登録する
3. 秘密鍵を、パスワード管理ソフトなど別の安全な場所にも控える。**なくすと、すでに配った端末へ更新を送れなくなる**
   （鍵を作り直して、各端末に新しい Client を入れ直すことになる）。誰かに見られたときも同じ（作り直す）

## 配るたび: Client だけの更新

1. `Client/onlipos/pubspec.yaml` の版を上げて main に入れる（Client を変えたら毎回上げる決まり）
2. タグを付けて push する（版は pubspec の「+」より前と同じ）
   ```bash
   git tag -a onliposos-client-v1.4.0 -m "更新の説明（端末の画面に出る。400 文字まで）"
   git push origin onliposos-client-v1.4.0
   ```
3. `.github/workflows/onliposos-client-release.yml` が、Linux 版をビルドして .deb にし、案内に署名して Releases に置く
   - `onliposos-client-v<版>`: .deb と案内（版ごとに残る）
   - `onliposos-update`: 端末が見に来る最新の案内（毎回置き直す）
4. 端末は「設定 > ソフトウェアの更新」で確認して入れる。入れた版が起動に 3 回続けて失敗したら、自動で OS に入っている版へ戻る

新しい Client が新しい OS を必要とするとき（ライブラリを足したなど）は、`OS/update/client-min-os.txt` に OS の版を 1 行書く。
端末が古い OS のときは「先に OS を新しくしてください」と出して、取り込まない。

## 配るたび: OS 自体の更新

`onliposos-v<版>` のタグ（ISO のリリース。`OS/VERSION` と同じ版）を push すると、`.github/workflows/onliposos-release.yml` が
ISO と一緒に OS の更新の一式（`onliposos-os_<版>.tar.zst` と `.sig`）も作って署名し、案内（`onliposos-update`）を置き直す。
Client の項目は、いま配っている案内から引き継ぐ（Client の更新のときも、OS の項目を引き継ぐ）。
署名の鍵（Secrets）がなければ、ISO だけを配る（警告が出る）。

- 一式の中身は、`OS/rootfs` のうち `onliposos-os-update` の `ALLOWED` に当たるファイルだけ（`make-os-bundle.sh` が選ぶ）。
  増やすときは、`ALLOWED` と `OS/test/os-update-test.sh` を一緒に直す
- **sudoers・passwd・ホスト名など、触ってはいけないものは、更新では変えられない**（変えたいときは、新しい ISO で入れ直す）
- 古い版（この機能が入る前）の ISO には `onliposos-os-update` がないので、OS の更新は使えない

## 自分のサーバーから配る

案内（`update-manifest.json` と `.sig`）と .deb を https で置き、端末の `/etc/onliposos/update-url` の 1 行目に案内の URL を書く
（root だけが書ける）。署名の鍵は上と同じ。

## 試す

```bash
OS/test/update-sign-test.sh       # 署名・検証
OS/test/client-select-test.sh     # 起動する Client の選び方・異常終了の扱い
OS/test/os-update-test.sh         # OS の更新（署名・許す場所・版・戻す・起動の見守り）
```
