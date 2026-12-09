/// OnLiPosOS の更新の案内（update-manifest.json）と、その署名の確認。
///
/// 案内は配布元（GitHub Releases）に置かれ、Ed25519 の署名ファイル（update-manifest.json.sig、base64）が付く。
/// 署名の公開鍵はこの Client に埋め込み、署名が合わない案内・鍵が未設定のときは何も取り込まない。
/// 案内には、取り込むファイルの URL・SHA-256・大きさが書いてあるので、ファイル自体の改ざんも防げる。
/// Flutter に依存しない（`dart run` で動かして確かめられるように）。
library;

import 'dart:convert';

import 'package:cryptography/cryptography.dart';

class UpdateException implements Exception {
  final String message;
  const UpdateException(this.message);

  @override
  String toString() => message;
}

class UpdateKeys {
  /// 公式の更新の署名の公開鍵（Ed25519 の生の 32 バイトを base64 にしたもの。`OS/update/gen-key.sh` が出す）。
  /// 空のときは更新を使えない（鍵を決める前に配った Client が、不明な署名を信用しないため）
  static const official = 'euSrsiRCQQmQl54QxUXtP5T/aBRBUZTCdAkYuISEqHA=';
}

/// 版の比較（`1.3.3`・`1.3.3+10`・`1.3.3-rc1` の数字の部分だけ見る）
int compareVersions(String a, String b) {
  List<int> parts(String v) => v
      .split(RegExp(r'[+-]'))
      .first
      .split('.')
      .map((p) => int.tryParse(p) ?? 0)
      .toList();
  final x = parts(a), y = parts(b);
  for (var i = 0; i < (x.length > y.length ? x.length : y.length); i++) {
    final l = i < x.length ? x[i] : 0, r = i < y.length ? y[i] : 0;
    if (l != r) return l < r ? -1 : 1;
  }
  return 0;
}

/// 配布する 1 つのファイル（Client の .deb など）
class ReleaseAsset {
  final String version;
  final Uri url;
  final String sha256;
  final int size;

  /// この版を動かせる OnLiPosOS の最低の版（なければ null）
  final String? minOs;
  final String notes;

  const ReleaseAsset({
    required this.version,
    required this.url,
    required this.sha256,
    required this.size,
    this.minOs,
    this.notes = '',
  });

  factory ReleaseAsset.fromJson(Map<String, dynamic> json) {
    final url = Uri.tryParse('${json['url']}');
    final sha = '${json['sha256']}'.toLowerCase();
    final size = json['size'];
    final version = '${json['version']}';
    if (url == null || url.scheme != 'https' || url.host.isEmpty) {
      throw const UpdateException('更新の案内の URL が https ではありません');
    }
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(sha)) {
      throw const UpdateException('更新の案内の SHA-256 が正しくありません');
    }
    if (size is! int || size <= 0 || size > 4 * 1024 * 1024 * 1024) {
      throw const UpdateException('更新の案内の大きさが正しくありません');
    }
    // 版は保存先のフォルダー名にも使うので、数字・英字・. + - だけに絞る
    if (!RegExp(r'^[0-9][0-9A-Za-z.+-]{0,31}$').hasMatch(version)) {
      throw const UpdateException('更新の案内の版が正しくありません');
    }
    return ReleaseAsset(
      version: version,
      url: url,
      sha256: sha,
      size: size,
      minOs: json['min_os'] == null ? null : '${json['min_os']}',
      notes: '${json['notes'] ?? ''}',
    );
  }
}

class UpdateManifest {
  final DateTime issuedAt;
  final String channel;
  final ReleaseAsset? client;

  /// arm64（Raspberry Pi など）用の Client。amd64 用の [client] とは別の .deb
  final ReleaseAsset? clientArm64;
  final ReleaseAsset? os;

  const UpdateManifest({
    required this.issuedAt,
    required this.channel,
    this.client,
    this.clientArm64,
    this.os,
  });

  /// この端末の CPU（`amd64` / `arm64`）に合う Client。なければ null
  /// （別の CPU 用の .deb を取り込まない）
  ReleaseAsset? clientFor(String architecture) =>
      architecture == 'arm64' ? clientArm64 : client;

  static const maxBytes = 64 * 1024;

  /// 署名を確かめてから読む。署名が合わない・鍵が未設定・形式が違うときは [UpdateException]
  static Future<UpdateManifest> verifyAndParse(
    List<int> bytes,
    String signatureBase64, {
    required String publicKey,
  }) async {
    if (publicKey.isEmpty) {
      throw const UpdateException('更新の署名の鍵が設定されていないので、更新は使えません');
    }
    if (bytes.length > maxBytes) {
      throw const UpdateException('更新の案内が大きすぎます');
    }
    final List<int> key, sig;
    try {
      key = base64Decode(publicKey);
      sig = base64Decode(signatureBase64.trim());
    } on FormatException {
      throw const UpdateException('更新の署名の形式が正しくありません');
    }
    if (key.length != 32 || sig.length != 64) {
      throw const UpdateException('更新の署名の形式が正しくありません');
    }
    final ok = await Ed25519().verify(
      bytes,
      signature: Signature(
        sig,
        publicKey: SimplePublicKey(key, type: KeyPairType.ed25519),
      ),
    );
    if (!ok) throw const UpdateException('更新の案内の署名が正しくありません。取り込みません');

    final Object? parsed;
    try {
      parsed = jsonDecode(utf8.decode(bytes));
    } on FormatException {
      throw const UpdateException('更新の案内を読めません');
    }
    if (parsed is! Map<String, dynamic> || parsed['format'] != 1) {
      throw const UpdateException('このアプリでは読めない形式の更新の案内です');
    }
    final Map<String, dynamic> doc = parsed;
    final issued = DateTime.tryParse('${doc['issued_at']}');
    if (issued == null) throw const UpdateException('更新の案内の日時が正しくありません');
    Map<String, dynamic>? asset(String name) {
      final v = doc[name];
      return v is Map<String, dynamic> ? v : null;
    }

    final client = asset('client'),
        clientArm64 = asset('client_arm64'),
        os = asset('os');
    return UpdateManifest(
      issuedAt: issued.toUtc(),
      channel: '${doc['channel'] ?? 'stable'}',
      client: client == null ? null : ReleaseAsset.fromJson(client),
      clientArm64: clientArm64 == null
          ? null
          : ReleaseAsset.fromJson(clientArm64),
      os: os == null ? null : ReleaseAsset.fromJson(os),
    );
  }
}
