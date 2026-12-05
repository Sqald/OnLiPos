/// OnLiPos Client だけを新しい版にする（OnLiPosOS の「インストール済み」と「USB に保存あり」で使う）。
///
/// 新しい版は OS の領域（/opt/onlipos）ではなく、データの領域（`$ONLIPOSOS_DATA_DIR/app`）に置く。
/// - インストール済み: データの領域は OS の更新・入れ直しとは別の btrfs サブボリューム
/// - USB に保存あり: データの領域は USB の保存用の領域（ISO を書き直さない限り残る）
/// どちらも、端末の登録・未送信の会計・設定には触れない。
///
/// 並び: `app/versions/<版>/`（Client の一式）、`app/current`・`app/previous`（そこへの相対リンク）。
/// 切り替えはリンクの付け替え（rename）だけなので、途中で電源が切れても古い版か新しい版のどちらかで起動する。
/// 起動側（`/usr/lib/onliposos/client-select`）は、OS に入っている版より新しいときだけ `current` を使い、
/// 続けて異常終了する版は使わずに戻す。
/// Flutter に依存しない（`dart run` で動かして確かめられるように）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;

import 'update_manifest.dart';

typedef Runner = Future<ProcessResult> Function(String exe, List<String> args);

enum UpdateStatus { upToDate, available, needsNewerOs }

class UpdateCheck {
  final UpdateStatus status;
  final UpdateManifest manifest;
  final ReleaseAsset? asset;
  const UpdateCheck(this.status, this.manifest, this.asset);
}

class ClientUpdater {
  /// 配布元の案内（Public の Releases に、版を付けて配るたびに置き直す）
  static const defaultManifestUrl =
      'https://github.com/Sqald/OnLiPos/releases/download/onliposos-update/update-manifest.json';

  ClientUpdater({
    required this.currentVersion,
    this.osVersion = '',
    http.Client? httpClient,
    Directory? appDir,
    String? publicKey,
    Uri? manifestUrl,
    Runner? run,
  }) : _http = httpClient ?? http.Client(),
       _root = (appDir ?? defaultAppDir()).path,
       _publicKey = publicKey ?? UpdateKeys.official,
       manifestUrl = manifestUrl ?? defaultUrl(),
       _run = run ?? Process.run;

  /// いま動いている Client の版
  final String currentVersion;
  final String osVersion;
  final Uri manifestUrl;
  final http.Client _http;
  final String _root;
  final String _publicKey;
  final Runner _run;
  bool _busy = false;

  static Directory defaultAppDir() {
    final data =
        Platform.environment['ONLIPOSOS_DATA_DIR'] ??
        '/var/lib/onliposos/client';
    return Directory('$data/app');
  }

  /// 配布元を変える（自分で配るとき）。管理者だけが書ける /etc/onliposos/update-url の 1 行目
  static Uri defaultUrl() {
    try {
      final line = File('/etc/onliposos/update-url')
          .readAsLinesSync()
          .map((l) => l.trim())
          .firstWhere((l) => l.isNotEmpty);
      return Uri.parse(line);
    } on Object {
      return Uri.parse(defaultManifestUrl);
    }
  }

  // ---- いまの状態 ----------------------------------------------------

  String? _linkVersion(String name) {
    try {
      final target = Link('$_root/$name').targetSync();
      return target.split('/').where((p) => p.isNotEmpty).last;
    } on FileSystemException {
      return null;
    }
  }

  /// 次の起動で使う更新済みの版（なければ null＝OS に入っている版）
  String? get installedVersion => _linkVersion('current');

  /// 戻せる 1 つ前の版
  String? get previousVersion => _linkVersion('previous');

  /// 起動に続けて失敗したので、起動の仕組みが使わなくした版（`app/bad/<版>`）
  List<String> get badVersions {
    try {
      return Directory('$_root/bad')
          .listSync(followLinks: false)
          .map((e) => e.path.split('/').last)
          .toList()
        ..sort();
    } on FileSystemException {
      return const [];
    }
  }

  // ---- 確認 ---------------------------------------------------------

  Future<List<int>> _get(Uri url, {required int limit}) async {
    final http.StreamedResponse response;
    try {
      response = await _http
          .send(http.Request('GET', url))
          .timeout(const Duration(seconds: 20));
    } on Object catch (e) {
      throw UpdateException('更新の案内を取得できません（${e.runtimeType}）');
    }
    if (response.statusCode != 200) {
      throw UpdateException('更新の案内を取得できません（HTTP ${response.statusCode}）');
    }
    final bytes = <int>[];
    await for (final chunk in response.stream.timeout(
      const Duration(seconds: 20),
    )) {
      bytes.addAll(chunk);
      if (bytes.length > limit) throw const UpdateException('更新の案内が大きすぎます');
    }
    return bytes;
  }

  /// 配布元の案内を取り、署名を確かめて、いまの版と比べる
  Future<UpdateCheck> check() async {
    final bytes = await _get(manifestUrl, limit: UpdateManifest.maxBytes);
    final sig = await _get(Uri.parse('$manifestUrl.sig'), limit: 1024);
    final manifest = await UpdateManifest.verifyAndParse(
      bytes,
      utf8.decode(sig, allowMalformed: true),
      publicKey: _publicKey,
    );
    await _rejectReplay(manifest);

    final asset = manifest.client;
    if (asset == null) {
      return UpdateCheck(UpdateStatus.upToDate, manifest, null);
    }
    // 取り込み済みで再起動を待っている版より新しくなければ、新しい更新ではない
    final newest = [
      currentVersion,
      ?installedVersion,
    ].reduce((a, b) => compareVersions(a, b) >= 0 ? a : b);
    if (compareVersions(asset.version, newest) <= 0) {
      return UpdateCheck(UpdateStatus.upToDate, manifest, asset);
    }
    final minOs = asset.minOs;
    if (minOs != null && compareVersions(osVersion, minOs) < 0) {
      return UpdateCheck(UpdateStatus.needsNewerOs, manifest, asset);
    }
    return UpdateCheck(UpdateStatus.available, manifest, asset);
  }

  /// すでに見た案内より古いもの（昔の案内の使い回し）は取り込まない
  Future<void> _rejectReplay(UpdateManifest manifest) async {
    final file = File('$_root/seen');
    DateTime? seen;
    try {
      seen = DateTime.tryParse(await file.readAsString());
    } on FileSystemException {
      seen = null;
    }
    if (seen != null && manifest.issuedAt.isBefore(seen)) {
      throw const UpdateException('古い更新の案内です。取り込みません');
    }
    await Directory(_root).create(recursive: true);
    await file.writeAsString(manifest.issuedAt.toIso8601String());
  }

  // ---- 取り込み ------------------------------------------------------

  /// 案内の [check] で見つかった版をダウンロードして切り替える。
  /// 切り替えたあとは Client を終了すれば（起動の仕組みが）新しい版で立ち上げ直す
  Future<void> install(
    UpdateCheck check, {
    void Function(int received, int total)? onProgress,
  }) async {
    final asset = check.asset;
    if (check.status != UpdateStatus.available || asset == null) {
      throw const UpdateException('取り込める更新がありません');
    }
    if (_busy) throw const UpdateException('ほかの更新を処理中です');
    _busy = true;
    final work = Directory('$_root/tmp');
    try {
      await Directory(_root).create(recursive: true);
      if (await work.exists()) await work.delete(recursive: true);
      await work.create(recursive: true);
      await _ensureFreeSpace(asset.size);

      final deb = File('${work.path}/client.deb');
      await _download(asset, deb, onProgress);
      final out = Directory('${work.path}/x');
      final result = await _run('dpkg-deb', ['-x', deb.path, out.path]);
      if (result.exitCode != 0) {
        throw const UpdateException('ダウンロードしたファイルを開けません');
      }
      final bundle = Directory('${out.path}/opt/onlipos');
      if (!await File('${bundle.path}/onlipos').exists()) {
        throw const UpdateException('ダウンロードしたファイルに Client が入っていません');
      }
      await File('${bundle.path}/VERSION').writeAsString('${asset.version}\n');

      final versions = Directory('$_root/versions');
      await versions.create(recursive: true);
      final dest = Directory('${versions.path}/${asset.version}');
      if (await dest.exists()) await dest.delete(recursive: true);
      await bundle.rename(dest.path);

      final before = installedVersion;
      await _point('current', 'versions/${asset.version}');
      if (before != null && before != asset.version) {
        await _point('previous', 'versions/$before');
      }
      await _forget('bad/${asset.version}');
      await _prune();
    } finally {
      _busy = false;
      if (await work.exists()) await work.delete(recursive: true);
    }
  }

  Future<void> _ensureFreeSpace(int size) async {
    try {
      final r = await _run('df', ['-Pk', _root]);
      final lines = '${r.stdout}'.trim().split('\n');
      final free = int.parse(lines.last.trim().split(RegExp(r'\s+'))[3]) * 1024;
      // ダウンロードと展開で、ファイルの大きさの 4 倍ほど要る
      if (free < size * 4) {
        throw const UpdateException('空き容量が足りません');
      }
    } on UpdateException {
      rethrow;
    } on Object {
      // 調べられないときは進める（足りなければ書き込みの失敗で止まる）
    }
  }

  Future<void> _download(
    ReleaseAsset asset,
    File dest,
    void Function(int received, int total)? onProgress,
  ) async {
    final http.StreamedResponse response;
    try {
      response = await _http
          .send(http.Request('GET', asset.url))
          .timeout(const Duration(seconds: 30));
    } on Object catch (e) {
      throw UpdateException('ダウンロードできません（${e.runtimeType}）');
    }
    if (response.statusCode != 200) {
      throw UpdateException('ダウンロードできません（HTTP ${response.statusCode}）');
    }
    final sink = dest.openWrite();
    final hash = Sha256().newHashSink();
    var received = 0;
    try {
      await for (final chunk in response.stream.timeout(
        const Duration(seconds: 60),
      )) {
        received += chunk.length;
        // 案内の大きさを超えて送ってくるものは止める
        if (received > asset.size) {
          throw const UpdateException('ダウンロードのファイルが案内より大きいです');
        }
        hash.add(chunk);
        sink.add(chunk);
        onProgress?.call(received, asset.size);
      }
    } on UpdateException {
      rethrow;
    } on Object catch (e) {
      throw UpdateException('ダウンロードが途中で止まりました（${e.runtimeType}）');
    } finally {
      await sink.close();
    }
    hash.close();
    final digest = (await hash.hash()).bytes
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    if (received != asset.size || digest != asset.sha256) {
      await dest.delete();
      throw const UpdateException('ダウンロードしたファイルが案内と合いません。取り込みません');
    }
  }

  // ---- 戻す ---------------------------------------------------------

  /// 1 つ前の版に戻す。前の版がなければ、OS に入っている版に戻す
  Future<void> rollback() async {
    final current = installedVersion;
    if (current == null) {
      throw const UpdateException('戻せる更新がありません（OS に入っている版を使っています）');
    }
    final previous = previousVersion;
    if (previous != null) {
      await _point('current', 'versions/$previous');
      await _point('previous', 'versions/$current');
    } else {
      await _forget('current');
    }
  }

  // ---- 後始末 -------------------------------------------------------

  Future<void> _point(String name, String target) async {
    final temp = Link('$_root/$name.new');
    if (await temp.exists()) await temp.delete();
    await temp.create(target);
    await temp.rename('$_root/$name');
  }

  Future<void> _forget(String name) async {
    final path = '$_root/$name';
    final type = FileSystemEntity.typeSync(path, followLinks: false);
    if (type == FileSystemEntityType.link) {
      await Link(path).delete();
    } else if (type == FileSystemEntityType.file) {
      await File(path).delete();
    }
  }

  /// 使っていない古い版を消す（current と previous だけ残す）
  Future<void> _prune() async {
    final keep = {?installedVersion, ?previousVersion};
    final dir = Directory('$_root/versions');
    if (!await dir.exists()) return;
    await for (final e in dir.list(followLinks: false)) {
      final name = e.path.split('/').last;
      if (!keep.contains(name)) await e.delete(recursive: true);
    }
  }
}
