/// OnLiPosOS（OnLiPos Client だけが動く Linux）の上で動いているかの判定と、OS の操作。
///
/// OnLiPosOS は `/etc/onliposos-release` を置き、キオスクのセッションで次の環境変数を渡す。
/// - `ONLIPOSOS_MODE`: `installed`（インストール済み） / `live`（USB からのお試し起動） / `install`（インストール画面）
/// - `CREDENTIALS_DIRECTORY`: systemd が TPM から取り出した鍵（`onlipos-store-key`）の置き場所
library;

import 'dart:io';

import 'package:flutter/foundation.dart';

class OnLiPosOS {
  static const releasePath = '/etc/onliposos-release';
  static const storeKeyName = 'onlipos-store-key';

  /// テストで差し替える（null なら実際の環境を見る）
  @visibleForTesting
  static bool? runningOverride;
  @visibleForTesting
  static String? modeOverride;

  static bool? _running;
  static Map<String, String>? _release;

  static bool get isRunning {
    if (runningOverride != null) return runningOverride!;
    if (kIsWeb || !Platform.isLinux) return false;
    return _running ??= File(releasePath).existsSync();
  }

  static String get mode =>
      modeOverride ?? Platform.environment['ONLIPOSOS_MODE'] ?? 'installed';

  /// USB からのお試し起動。端末の登録などは再起動すると消える
  static bool get isLive => isRunning && mode == 'live';

  /// USB からのインストールの起動。Client はインストール画面になる
  static bool get isInstaller => isRunning && mode == 'install';

  /// OnLiPosOS の版（例: 1.0.0）
  static String get version => _readRelease()['VERSION'] ?? '';

  static Map<String, String> _readRelease() {
    if (_release != null) return _release!;
    final values = <String, String>{};
    try {
      for (final line in File(releasePath).readAsLinesSync()) {
        final i = line.indexOf('=');
        if (i <= 0) continue;
        values[line.substring(0, i).trim()] = line
            .substring(i + 1)
            .trim()
            .replaceAll('"', '');
      }
    } on FileSystemException {
      // 読めなければ空のまま
    }
    return _release = values;
  }

  static File get storeFile {
    final dir =
        Platform.environment['ONLIPOSOS_DATA_DIR'] ??
        '/var/lib/onliposos/client';
    return File('$dir/secure-store');
  }

  /// systemd が置いた鍵のファイル。なければ null
  static File? get storeKeyFile {
    final dir = Platform.environment['CREDENTIALS_DIRECTORY'];
    if (dir == null || dir.isEmpty) return null;
    final file = File('$dir/$storeKeyName');
    return file.existsSync() ? file : null;
  }

  /// 電源を切る。キオスクのユーザーには polkit で許可してある
  static Future<bool> powerOff() => _systemctl('poweroff');

  static Future<bool> reboot() => _systemctl('reboot');

  /// 画面が2つあるとき、レジの画面と客用表示の画面を入れ替えて覚える
  static Future<bool> swapDisplays() async {
    try {
      final result = await Process.run('/usr/lib/onliposos/displays', ['swap']);
      return result.exitCode == 0;
    } on ProcessException {
      return false;
    }
  }

  static Future<bool> _systemctl(String action) async {
    try {
      final result = await Process.run('systemctl', [action]);
      return result.exitCode == 0;
    } on ProcessException {
      return false;
    }
  }
}
