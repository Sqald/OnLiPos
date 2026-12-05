/// 更新の案内の取得（署名の確認つき）と、案内に書かれたファイルのダウンロード。
/// Client だけの更新（client_updater.dart）と OS の更新（os_updater.dart）が共通で使う。
/// Flutter に依存しない。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;

import 'update_manifest.dart';

class ManifestClient {
  ManifestClient({
    required http.Client httpClient,
    required this.url,
    required this.publicKey,
    required this.stateDir,
  }) : _http = httpClient;

  final http.Client _http;
  final Uri url;
  final String publicKey;

  /// 見た案内の日時を覚える場所（古い案内の使い回しを断る）
  final String stateDir;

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

  /// 案内と署名を取り、署名を確かめて読む
  Future<UpdateManifest> fetch() async {
    final bytes = await _get(url, limit: UpdateManifest.maxBytes);
    final sig = await _get(Uri.parse('$url.sig'), limit: 1024);
    final manifest = await UpdateManifest.verifyAndParse(
      bytes,
      utf8.decode(sig, allowMalformed: true),
      publicKey: publicKey,
    );
    await _rejectReplay(manifest);
    return manifest;
  }

  /// すでに見た案内より古いもの（昔の案内の使い回し）は取り込まない
  Future<void> _rejectReplay(UpdateManifest manifest) async {
    final file = File('$stateDir/seen');
    DateTime? seen;
    try {
      seen = DateTime.tryParse(await file.readAsString());
    } on FileSystemException {
      seen = null;
    }
    if (seen != null && manifest.issuedAt.isBefore(seen)) {
      throw const UpdateException('古い更新の案内です。取り込みません');
    }
    await Directory(stateDir).create(recursive: true);
    await file.writeAsString(manifest.issuedAt.toIso8601String());
  }

  /// 案内に書かれたファイルを [dest] へ保存し、大きさと SHA-256 が案内と合うことを確かめる
  Future<void> download(
    ReleaseAsset asset,
    File dest, {
    Uri? from,
    void Function(int received, int total)? onProgress,
    bool checkHash = true,
  }) async {
    final http.StreamedResponse response;
    try {
      response = await _http
          .send(http.Request('GET', from ?? asset.url))
          .timeout(const Duration(seconds: 30));
    } on Object catch (e) {
      throw UpdateException('ダウンロードできません（${e.runtimeType}）');
    }
    if (response.statusCode != 200) {
      throw UpdateException('ダウンロードできません（HTTP ${response.statusCode}）');
    }
    final limit = checkHash ? asset.size : 4096;
    final sink = dest.openWrite();
    final hash = Sha256().newHashSink();
    var received = 0;
    try {
      await for (final chunk in response.stream.timeout(
        const Duration(seconds: 60),
      )) {
        received += chunk.length;
        // 案内の大きさを超えて送ってくるものは止める
        if (received > limit) {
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
    if (!checkHash) return;
    hash.close();
    final digest = (await hash.hash()).bytes
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join();
    if (received != asset.size || digest != asset.sha256) {
      await dest.delete();
      throw const UpdateException('ダウンロードしたファイルが案内と合いません。取り込みません');
    }
  }
}
