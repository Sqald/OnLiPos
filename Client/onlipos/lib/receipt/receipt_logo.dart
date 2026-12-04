/// レシートの先頭に印字するお店のロゴ。
/// 同期の設定（receipt_logo_enabled / receipt_logo_version）を見て、ロゴが変わったときだけ
/// サーバーから取り直し、白黒のラスター画像（ESC/POS の GS v 0）にして端末に保存する。
library;

import 'dart:convert';
import 'dart:developer' as developer;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:onlipos/api/pos_api_client.dart';
import 'package:onlipos/product/database_service.dart';
import 'package:sqflite/sqflite.dart';

class ReceiptLogo {
  ReceiptLogo._();

  /// 58mm 紙の印字幅（ドット）。80mm の機種でも中央に寄せて印字される
  static const maxWidth = 384;
  static const maxHeight = 192;
  static const _key = 'receipt_logo';

  static List<int>? _cached;
  static bool _loaded = false;

  /// テストで保存済みのロゴを読み直すとき
  @visibleForTesting
  static void resetCache() {
    _cached = null;
    _loaded = false;
  }

  /// 同期で受け取った設定に合わせて、保存しているロゴを更新する（失敗しても同期は止めない）
  static Future<void> refresh(Map<String, dynamic>? settings) async {
    if (settings == null) return;
    try {
      final db = await DatabaseService.instance.database;
      if (settings['receipt_logo_enabled'] != true) {
        await db.delete('catalog_meta', where: 'key = ?', whereArgs: [_key]);
        resetCache();
        return;
      }
      final version = settings['receipt_logo_version']?.toString() ?? '';
      final saved = await _readSaved(db);
      if (saved != null && saved['version'] == version) return;

      final response = await PosApiClient.send(
        'GET',
        '/api/v1/products/receipt_logo',
      );
      if (response.statusCode != 200) return;
      final raster = await rasterFromImage(response.bodyBytes);
      if (raster == null) return;
      await db.insert('catalog_meta', {
        'key': _key,
        'value': jsonEncode({
          'version': version,
          'raster': base64Encode(raster),
        }),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
      resetCache();
    } catch (e) {
      developer.log('Receipt logo error: $e');
    }
  }

  /// 印字するロゴのバイト列（ロゴを使わない・まだ取れていないときは null）
  static Future<List<int>?> bytes() async {
    if (_loaded) return _cached;
    try {
      final saved = await _readSaved(await DatabaseService.instance.database);
      final raster = saved?['raster'];
      _cached = raster is String ? base64Decode(raster) : null;
    } catch (_) {
      _cached = null;
    }
    _loaded = true;
    return _cached;
  }

  static Future<Map<String, dynamic>?> _readSaved(DatabaseExecutor db) async {
    final rows = await db.query(
      'catalog_meta',
      where: 'key = ?',
      whereArgs: [_key],
    );
    if (rows.isEmpty) return null;
    return jsonDecode(rows.first['value'] as String) as Map<String, dynamic>;
  }

  /// PNG / JPEG / WebP を、印字幅に収まる白黒のラスター命令にする
  static Future<List<int>?> rasterFromImage(Uint8List data) async {
    final probe = await ui.instantiateImageCodec(data);
    final first = (await probe.getNextFrame()).image;
    final w = first.width, h = first.height;
    first.dispose();
    probe.dispose();
    if (w == 0 || h == 0) return null;
    final scale = [
      maxWidth / w,
      maxHeight / h,
      1.0,
    ].reduce((a, b) => a < b ? a : b);
    final codec = await ui.instantiateImageCodec(
      data,
      targetWidth: (w * scale).round().clamp(1, maxWidth),
      targetHeight: (h * scale).round().clamp(1, maxHeight),
    );
    final image = (await codec.getNextFrame()).image;
    final rgba = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final result = rgba == null
        ? null
        : rasterFromRgba(rgba.buffer.asUint8List(), image.width, image.height);
    image.dispose();
    codec.dispose();
    return result;
  }

  /// RGBA の画素を白黒にして（透明は白、誤差拡散で中間色を表す）、中央揃えの GS v 0 にする
  @visibleForTesting
  static List<int> rasterFromRgba(Uint8List rgba, int width, int height) {
    final gray = Float64List(width * height);
    for (var i = 0; i < width * height; i++) {
      final a = rgba[i * 4 + 3] / 255;
      final l =
          0.299 * rgba[i * 4] +
          0.587 * rgba[i * 4 + 1] +
          0.114 * rgba[i * 4 + 2];
      gray[i] = l * a + 255 * (1 - a);
    }
    final bytesPerRow = (width + 7) ~/ 8;
    final bits = Uint8List(bytesPerRow * height);
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final i = y * width + x;
        final old = gray[i];
        final black = old < 128;
        if (black) bits[y * bytesPerRow + (x >> 3)] |= 0x80 >> (x & 7);
        final err = old - (black ? 0 : 255);
        if (x + 1 < width) gray[i + 1] += err * 7 / 16;
        if (y + 1 < height) {
          if (x > 0) gray[i + width - 1] += err * 3 / 16;
          gray[i + width] += err * 5 / 16;
          if (x + 1 < width) gray[i + width + 1] += err * 1 / 16;
        }
      }
    }
    return [
      0x1B, 0x61, 0x01, // 中央揃え
      0x1D, 0x76, 0x30, 0x00, // GS v 0（通常の大きさ）
      bytesPerRow & 0xFF, bytesPerRow >> 8, height & 0xFF, height >> 8,
      ...bits,
      0x0A,
      0x1B, 0x61, 0x00,
    ];
  }
}
