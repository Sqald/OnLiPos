/// LAN接続のESC/POSレシートプリンターへの印字と、キャッシュドロアの開放。
/// 印字する内容は receipt_layout.dart / slips.dart で組み立て、ここでは送信だけを行う。
library;

import 'dart:async';
import 'dart:developer' as developer;
import 'dart:io';

import 'package:charset_converter/charset_converter.dart';
import 'package:flutter/foundation.dart';
import 'package:onlipos/storage/secure_store.dart';
import 'package:onlipos/ui/app_session.dart';
import 'package:onlipos/receipt/receipt_document.dart';
import 'package:onlipos/receipt/receipt_layout.dart';
import 'package:onlipos/receipt/receipt_logo.dart';
import 'package:onlipos/receipt/slips.dart';

enum PrintResult {
  printed,

  /// プリンターのIPアドレスが設定されていない
  notConfigured,

  /// 接続できない・途中で切れた
  failed;

  bool get ok => this == PrintResult.printed;

  /// 画面で知らせる文（印字できたときは null）
  String? get problem => switch (this) {
    printed => null,
    notConfigured => 'レシートプリンターが設定されていません',
    failed => 'プリンターに接続できませんでした。電源・用紙・通信を確認してください',
  };
}

class ReceiptPrinter {
  static const _storage = SecureStore();
  static const _port = 9100;
  static const _timeout = Duration(seconds: 3);
  static const _limit = Duration(seconds: 12);
  static const _defaultKick = '27,112,0,50,250';

  @visibleForTesting
  static int? portOverride;

  @visibleForTesting
  static Future<List<int>> Function(String text)? encoderOverride;

  // 印字の順番が入れ替わったり、同時に接続したりしないよう1件ずつ送る
  static Future<void> _queue = Future.value();

  @visibleForTesting
  static void resetQueue() => _queue = Future.value();

  static Future<String> storeName([String fallback = 'お会計']) async {
    final name = await _storage.read(key: 'StoreName');
    return name == null || name.isEmpty ? fallback : name;
  }

  /// キャッシュドロアを開く（レジ金の点検・精算・開設・入出金のとき）
  static Future<PrintResult> openDrawer() async => _send(await _kick());

  /// 会計・返品のレシート。[drawer] を true にすると、同じ通信でドロアも開く
  static Future<PrintResult> printReceipt(
    ReceiptDocument document, {
    bool reprint = false,
    bool drawer = false,
  }) async => _print(
    ReceiptLayout.lines(document, reprint: reprint),
    drawer: drawer,
    logo: true,
  );

  static Future<PrintResult> printHoldSlip({
    required int holdNumber,
    required String operatorName,
    required int totalAmount,
    required List<Map<String, dynamic>> details,
  }) async => _print(
    Slips.hold(
      storeName: await storeName(),
      holdNumber: holdNumber,
      operatorName: operatorName,
      totalAmount: totalAmount,
      details: details,
    ),
  );

  static Future<PrintResult> printPickup({
    required int amount,
    required String employeeName,
    String? reason,
  }) async => _print(
    Slips.pickup(
      storeName: await storeName(),
      amount: amount,
      employeeName: employeeName,
      reason: reason,
    ),
    drawer: true,
  );

  static Future<PrintResult> printFormalReceipt({
    required Map<String, dynamic> receipt,
    required bool reissue,
  }) async => _print(
    Slips.formalReceipt(
      storeName: await storeName(),
      receipt: receipt,
      reissue: reissue,
    ),
    logo: true,
  );

  static Future<PrintResult> printRegisterReport(
    Map<String, dynamic> report,
  ) async => _print(
    Slips.registerReport(storeName: await storeName(), report: report),
  );

  /// [logo] を true にすると、お店のロゴ（設定で使うときだけ）を先頭に印字する
  static Future<PrintResult> _print(
    List<ReceiptLine> lines, {
    bool drawer = false,
    bool logo = false,
  }) async => _send([
    if (drawer) ...await _kick(),
    ...await encode(
      AppSession.instance.training ? trainingLines(lines) : lines,
      logo: logo ? await ReceiptLogo.bytes() : null,
    ),
  ]);

  /// 練習モードの印字は、最初と最後に「練習」と入れる
  @visibleForTesting
  static List<ReceiptLine> trainingLines(List<ReceiptLine> lines) => [
    _trainingMark,
    const ReceiptLine('売上には計上されません', align: 1),
    ...lines,
    _trainingMark,
  ];

  static const _trainingMark = ReceiptLine(
    '＊＊ 練習 ＊＊',
    align: 1,
    bold: true,
    size: 3,
  );

  static Future<List<int>> _kick() async {
    final command = await _storage.read(key: 'DrawerKickCommand');
    final source = command == null || command.trim().isEmpty
        ? _defaultKick
        : command;
    return [
      for (final part in source.split(','))
        (int.tryParse(part.trim()) ?? 0) & 0xFF,
    ];
  }

  static Future<PrintResult> _send(List<int> bytes) {
    // 1件が止まっても、次の印字が待ち続けないように時間で区切る
    final result = _queue.then(
      (_) =>
          _transmit(bytes).timeout(_limit, onTimeout: () => PrintResult.failed),
    );
    _queue = result.then((_) {});
    return result;
  }

  static Future<PrintResult> _transmit(List<int> bytes) async {
    final String? ip;
    try {
      ip = await _storage.read(key: 'PrinterIP');
    } catch (e) {
      developer.log('Printer settings error: $e');
      return PrintResult.failed;
    }
    if (ip == null || ip.trim().isEmpty) return PrintResult.notConfigured;

    Socket? socket;
    try {
      socket = await Socket.connect(
        ip.trim(),
        portOverride ?? _port,
        timeout: _timeout,
      );
      socket.add(bytes);
      await socket.flush().timeout(_timeout);
      // 送り終えてから閉じる（すぐに切ると、最後まで印字されないことがある）
      await socket.close().timeout(_timeout);
      return PrintResult.printed;
    } catch (e) {
      developer.log('Printer error: $e');
      return PrintResult.failed;
    } finally {
      socket?.destroy();
    }
  }

  /// 印字する行を ESC/POS のバイト列にする
  @visibleForTesting
  static Future<List<int>> encode(
    List<ReceiptLine> lines, {
    List<int>? logo,
  }) async {
    final bytes = <int>[
      0x1B, 0x40, // 初期化
      0x1B, 0x52, 0x08, // 国際文字: 日本
      0x1B, 0x74, 0x01, // 文字コード表: カタカナ
      0x1C, 0x43, 0x01, // 漢字コード: Shift_JIS
      ...?logo,
    ];
    for (final line in lines) {
      if (line.qr != null) {
        bytes.addAll(_qrCode(line.qr!));
        bytes.add(0x0A);
        continue;
      }
      var style = 0;
      if (line.bold) style |= 0x08;
      if (line.size == 1 || line.size == 3) style |= 0x10;
      if (line.size == 2 || line.size == 3) style |= 0x20;
      bytes
        ..addAll([0x1B, 0x61, line.align])
        ..addAll([0x1B, 0x21, style])
        ..addAll(await encodeText(line.text))
        ..add(0x0A)
        ..addAll([0x1B, 0x21, 0x00]);
    }
    // カッターまで送ってから切る
    return bytes..addAll([
      0x1B, 0x61, 0x00, //
      0x0A, 0x0A, 0x0A, 0x0A, 0x0A, 0x0A, //
      0x1D, 0x56, 0x00,
    ]);
  }

  /// Shift_JIS にする。表せない文字があっても、その文字だけを「?」にして残りは印字する
  @visibleForTesting
  static Future<List<int>> encodeText(String text) async {
    if (text.isEmpty) return const [];
    // 日本のプリンターでは 0x5C が円記号になる
    final source = text.replaceAll('¥', r'\');
    try {
      return await _convert(source);
    } catch (_) {
      final bytes = <int>[];
      for (final rune in source.runes) {
        try {
          bytes.addAll(
            rune < 0x80 ? [rune] : await _convert(String.fromCharCode(rune)),
          );
        } catch (_) {
          bytes.add(0x3F);
        }
      }
      return bytes;
    }
  }

  static Future<List<int>> _convert(String text) async =>
      encoderOverride != null
      ? await encoderOverride!(text)
      : await CharsetConverter.encode('Shift_JIS', text);

  // QRコード（GS ( k）。モデル2・モジュールサイズ4・誤り訂正レベルL
  static List<int> _qrCode(String text) {
    final data = text.codeUnits.map((c) => c & 0xFF).toList();
    final length = data.length + 3;
    return [
      0x0A,
      0x1B, 0x61, 0x01, // 中央揃え
      0x1D, 0x28, 0x6B, 0x04, 0x00, 0x31, 0x41, 0x32, 0x00, // モデル
      0x1D, 0x28, 0x6B, 0x03, 0x00, 0x31, 0x43, 0x04, // モジュールサイズ
      0x1D, 0x28, 0x6B, 0x03, 0x00, 0x31, 0x45, 0x30, // 誤り訂正レベル
      0x1D, 0x28, 0x6B, length % 256, length ~/ 256, 0x31, 0x50, 0x30,
      ...data,
      0x1D, 0x28, 0x6B, 0x03, 0x00, 0x31, 0x51, 0x30, // 印字
    ];
  }
}
