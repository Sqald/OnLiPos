/// OnLiPosOS 自体（設定ファイル・起動のスクリプト）の更新。
///
/// Client は、署名を確かめた案内に従って更新の一式（tar.zst）とその署名をダウンロードし、
/// root で動く `onliposos-os-update`（sudo で呼ぶ）に渡す。署名・中身・版の検査は root 側でもう一度行う
/// （Client は管理者権限のない pos ユーザーなので、渡されたものを信用しない）。
/// 取り込んだあと、再起動後に Client が立ち上がって [confirmWhenStarted] を呼ばないまま次の起動になると、
/// 自動で元に戻る。Debian のパッケージ（カーネルなど）の更新は含まない。
/// Flutter に依存しない。
library;

import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;

import 'client_updater.dart';
import 'manifest_client.dart';
import 'update_manifest.dart';

class OsUpdateCheck {
  final UpdateStatus status;
  final UpdateManifest manifest;
  final ReleaseAsset? asset;
  const OsUpdateCheck(this.status, this.manifest, this.asset);
}

/// `onliposos-os-update status` の結果
class OsUpdateState {
  final String version;

  /// 取り込んだあと、再起動して立ち上がるのを確かめている途中
  final bool pending;
  final bool canRollback;
  final String? rollbackFrom;
  final String lastResult;

  const OsUpdateState({
    required this.version,
    required this.pending,
    required this.canRollback,
    this.rollbackFrom,
    this.lastResult = '',
  });

  factory OsUpdateState.parse(String text) {
    final values = <String, String>{};
    for (final line in text.split('\n')) {
      final i = line.indexOf('=');
      if (i > 0) values[line.substring(0, i)] = line.substring(i + 1).trim();
    }
    return OsUpdateState(
      version: values['version'] ?? '',
      pending: values['pending'] == 'yes',
      canRollback: values['rollback'] == 'yes',
      rollbackFrom: (values['rollback_from'] ?? '').isEmpty
          ? null
          : values['rollback_from'],
      lastResult: values['last_result'] ?? '',
    );
  }
}

class OsUpdater {
  /// root で動く更新のスクリプト（sudoers が、この呼び方だけを pos に許している）
  static const helper = '/usr/sbin/onliposos-os-update';

  OsUpdater({
    required this.currentVersion,
    http.Client? httpClient,
    Directory? workDir,
    Directory? stateDir,
    String? publicKey,
    Uri? manifestUrl,
    Runner? run,
  }) : _work = (workDir ?? defaultWorkDir()).path,
       _run = run ?? Process.run {
    _manifests = ManifestClient(
      httpClient: httpClient ?? http.Client(),
      url: manifestUrl ?? ClientUpdater.defaultUrl(),
      publicKey: publicKey ?? UpdateKeys.official,
      stateDir: (stateDir ?? ClientUpdater.defaultAppDir()).path,
    );
  }

  final String currentVersion;
  final String _work;
  final Runner _run;
  late final ManifestClient _manifests;

  /// sudoers が許している場所（/var/lib/onliposos/client/os-update）と同じ
  static Directory defaultWorkDir() {
    final data =
        Platform.environment['ONLIPOSOS_DATA_DIR'] ??
        '/var/lib/onliposos/client';
    return Directory('$data/os-update');
  }

  String get _bundle => '$_work/bundle.tar.zst';
  String get _signature => '$_work/bundle.tar.zst.sig';

  Future<OsUpdateCheck> check() async {
    final manifest = await _manifests.fetch();
    final asset = manifest.os;
    if (asset == null || compareVersions(asset.version, currentVersion) <= 0) {
      return OsUpdateCheck(UpdateStatus.upToDate, manifest, asset);
    }
    return OsUpdateCheck(UpdateStatus.available, manifest, asset);
  }

  /// ダウンロードして、root のスクリプトに取り込ませる。取り込んだあとは再起動が要る
  Future<void> install(
    OsUpdateCheck check, {
    void Function(int received, int total)? onProgress,
  }) async {
    final asset = check.asset;
    if (check.status != UpdateStatus.available || asset == null) {
      throw const UpdateException('取り込める OS の更新がありません');
    }
    final dir = Directory(_work);
    try {
      if (await dir.exists()) await dir.delete(recursive: true);
      await dir.create(recursive: true);
      await _manifests.download(asset, File(_bundle), onProgress: onProgress);
      // 一式の署名（root 側が公開鍵で確かめる）。案内の SHA-256 には含まれないので、大きさだけ制限する
      await _manifests.download(
        asset,
        File(_signature),
        from: Uri.parse('${asset.url}.sig'),
        checkHash: false,
      );
      final result = await _run('sudo', [
        '-n',
        helper,
        'apply',
        _bundle,
        _signature,
      ]);
      if (result.exitCode != 0) throw UpdateException(_reason(result));
    } finally {
      if (await dir.exists()) await dir.delete(recursive: true);
    }
  }

  /// 取り込む前のファイルに戻す。戻したあとは再起動が要る
  Future<void> rollback() async {
    final result = await _run('sudo', ['-n', helper, 'rollback']);
    if (result.exitCode != 0) throw UpdateException(_reason(result));
  }

  Future<OsUpdateState> state() async {
    final result = await _run('sudo', ['-n', helper, 'status']);
    if (result.exitCode != 0) throw UpdateException(_reason(result));
    return OsUpdateState.parse('${result.stdout}');
  }

  static String _reason(ProcessResult result) {
    final text = '${result.stderr}'.trim().split('\n').first;
    final reason = text.startsWith('ERROR ') ? text.substring(6) : text;
    return reason.isEmpty ? 'OS の更新に失敗しました（終了コード ${result.exitCode}）' : reason;
  }

  /// OS の更新を取り込んだあとの起動で、Client が立ち上がったと root のスクリプトに伝える
  /// （伝えないまま次の起動になると、更新は取り消される）。更新がなければ何も起きない。
  /// 立ち上がってすぐ電源を切られたときに戻らないよう、少し待ってから伝える
  static Future<void> confirmWhenStarted({
    Duration after = const Duration(seconds: 30),
    Runner? run,
  }) async {
    await Future<void>.delayed(after);
    try {
      await (run ?? Process.run)('sudo', ['-n', helper, 'confirm']);
    } on Object {
      // 更新の仕組みがない OS・古い OS では何もしない
    }
  }
}
