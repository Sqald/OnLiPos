/// 端末認証トークンなど、秘密の値の保管先。
///
/// - ふつうの端末（Windows / macOS / Android / iOS / Linux デスクトップ）:
///   OS の安全な保管領域（flutter_secure_storage）。
/// - OnLiPosOS（インストール済み）: 自動ログインではキーリングを開けないため、
///   TPM に封印した鍵（systemd の暗号化クレデンシャル）で暗号化したファイルに保存する。
///   鍵は起動時に systemd が `$CREDENTIALS_DIRECTORY` へ置く（メモリ上だけ）。
/// - OnLiPosOS のお試し起動（Live）: メモリにだけ持つ（再起動すると消える）。
///
/// 呼び出し側は `const SecureStore()` を FlutterSecureStorage と同じように使う。
library;

import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:onlipos/os/onliposos.dart';

class SecureStore {
  const SecureStore();

  /// テストや OS の判定で差し替える
  static SecureBackend? _backend;
  static set backend(SecureBackend? value) => _backend = value;

  static SecureBackend get _active => _backend ??= _select();

  static SecureBackend _select() {
    if (!kIsWeb && OnLiPosOS.isRunning) {
      if (OnLiPosOS.isLive || OnLiPosOS.isInstaller) {
        return MemorySecureBackend();
      }
      final key = OnLiPosOS.storeKeyFile;
      if (key == null) {
        throw const SecureStoreUnavailable(
          'OnLiPosOS の保管用の鍵が見つかりません。端末を再起動しても直らない場合は、OnLiPosOS を入れ直してください。',
        );
      }
      return EncryptedFileBackend(file: OnLiPosOS.storeFile, keyFile: key);
    }
    return const PlatformSecureBackend();
  }

  Future<String?> read({required String key}) => _active.read(key);

  /// value が null のときは消す（FlutterSecureStorage と同じ）
  Future<void> write({required String key, required String? value}) =>
      value == null ? _active.delete(key) : _active.write(key, value);

  Future<void> delete({required String key}) => _active.delete(key);
}

class SecureStoreUnavailable implements Exception {
  final String message;
  const SecureStoreUnavailable(this.message);
  @override
  String toString() => message;
}

abstract class SecureBackend {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

class PlatformSecureBackend implements SecureBackend {
  const PlatformSecureBackend();
  static const _storage = FlutterSecureStorage();

  @override
  Future<String?> read(String key) => _storage.read(key: key);
  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);
  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

class MemorySecureBackend implements SecureBackend {
  final Map<String, String> values = {};

  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}

/// 値をまとめて JSON にし、AES-256-GCM で暗号化して1つのファイルに保存する。
/// 書き込みは一時ファイルに書いてから置き換えるので、途中で電源が切れても壊れない。
/// 置き場所（/var/lib/onliposos/client）は Client を動かすユーザーだけが読める。
class EncryptedFileBackend implements SecureBackend {
  static const _magic = 'onlipos-store1:';
  static final _algorithm = AesGcm.with256bits();

  final File file;
  final File keyFile;
  Map<String, String>? _values;
  SecretKey? _key;
  Future<void> _queue = Future.value();

  EncryptedFileBackend({required this.file, required this.keyFile});

  Future<SecretKey> _secretKey() async {
    if (_key != null) return _key!;
    final raw = (await keyFile.readAsBytes()).toList();
    // systemd-creds で作った鍵は base64 の文字列（末尾に改行がつくことがある）
    final text = utf8.decode(raw, allowMalformed: true).trim();
    final bytes = RegExp(r'^[A-Za-z0-9+/=]+$').hasMatch(text)
        ? base64Decode(text)
        : raw;
    if (bytes.length != 32) {
      throw const SecureStoreUnavailable('OnLiPosOS の保管用の鍵の形式が正しくありません。');
    }
    return _key = SecretKey(bytes);
  }

  Future<Map<String, String>> _load() async {
    if (_values != null) return _values!;
    if (!await file.exists()) return _values = {};
    final stored = (await file.readAsString()).trim();
    if (!stored.startsWith(_magic)) {
      throw const SecureStoreUnavailable('OnLiPosOS の保管ファイルを読めません。');
    }
    final box = SecretBox.fromConcatenation(
      base64Decode(stored.substring(_magic.length)),
      nonceLength: _algorithm.nonceLength,
      macLength: _algorithm.macAlgorithm.macLength,
    );
    final plain = await _algorithm.decrypt(box, secretKey: await _secretKey());
    final decoded = jsonDecode(utf8.decode(plain)) as Map<String, dynamic>;
    return _values = decoded.map((k, v) => MapEntry(k, v.toString()));
  }

  Future<void> _save(Map<String, String> values) async {
    final box = await _algorithm.encrypt(
      utf8.encode(jsonEncode(values)),
      secretKey: await _secretKey(),
    );
    await file.parent.create(recursive: true);
    final tmp = File('${file.path}.tmp');
    await tmp.writeAsString(
      _magic + base64Encode(box.concatenation()),
      flush: true,
    );
    await tmp.rename(file.path);
  }

  // 同時に書き込んでも後勝ちで消えないよう、変更は1つずつ順番に行う
  Future<void> _mutate(void Function(Map<String, String>) change) {
    final next = _queue.then((_) async {
      final values = Map<String, String>.from(await _load());
      change(values);
      await _save(values);
      _values = values;
    });
    _queue = next.catchError((_) {});
    return next;
  }

  @override
  Future<String?> read(String key) async {
    await _queue;
    return (await _load())[key];
  }

  @override
  Future<void> write(String key, String value) =>
      _mutate((v) => v[key] = value);

  @override
  Future<void> delete(String key) => _mutate((v) => v.remove(key));
}
