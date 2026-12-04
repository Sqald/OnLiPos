// 仮のプリンター（TCPサーバー）に送り、印字の内容と失敗したときの扱いを確認する
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onlipos/receipt/receipt_layout.dart';
import 'package:onlipos/receipt/receipt_logo.dart';
import 'package:onlipos/receipt/receipt_printer.dart';

class FakePrinter {
  late final ServerSocket server;
  final jobs = <List<int>>[];
  final _done = StreamController<void>.broadcast();

  Future<void> start() async {
    server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((socket) {
      final bytes = <int>[];
      socket.listen(
        bytes.addAll,
        onDone: () {
          jobs.add(bytes);
          _done.add(null);
          socket.destroy();
        },
        onError: (_) {},
      );
    });
    ReceiptPrinter.portOverride = server.port;
  }

  Future<void> waitFor(int count) async {
    while (jobs.length < count) {
      await _done.stream.first.timeout(const Duration(seconds: 5));
    }
  }
}

bool contains(List<int> bytes, List<int> part) {
  for (var i = 0; i + part.length <= bytes.length; i++) {
    var same = true;
    for (var j = 0; j < part.length && same; j++) {
      same = bytes[i + j] == part[j];
    }
    if (same) return true;
  }
  return false;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FakePrinter printer;
  final document = <String, dynamic>{
    'kind': 'sale',
    'store_name': 'SHOP',
    'receipt_number': 'a-b-1-00000001',
    'issued_at': '2026-11-24T12:34:56+09:00',
    'lines': <Map<String, dynamic>>[],
    'discounts': <Map<String, dynamic>>[],
    'tax_breakdown': <Map<String, dynamic>>[],
    'payments': [
      {'method': 0, 'amount': 500},
    ],
    'total_amount': 500,
    'tendered': 1000,
    'change': 500,
  };

  setUp(() async {
    HttpOverrides.global = null;
    ReceiptPrinter.encoderOverride = (text) async => utf8.encode(text);
    printer = FakePrinter();
    await printer.start();
    FlutterSecureStorage.setMockInitialValues({
      'PrinterIP': '127.0.0.1',
      'StoreName': 'SHOP',
    });
  });
  tearDown(() async {
    await printer.server.close();
    ReceiptPrinter.portOverride = null;
    ReceiptPrinter.encoderOverride = null;
  });

  test('レシートを印字し、現金のときは同じ通信でドロアを先に開く', () async {
    final result = await ReceiptPrinter.printReceipt(document, drawer: true);
    expect(result, PrintResult.printed);
    await printer.waitFor(1);
    final bytes = printer.jobs.single;
    expect(bytes.take(5), [27, 112, 0, 50, 250]);
    expect(contains(bytes, utf8.encode('SHOP')), isTrue);
    expect(contains(bytes, utf8.encode(r'お釣り  \500')), isTrue);
    expect(contains(bytes, ascii.encode('a-b-1-00000001')), isTrue);
    // 最後に切る
    expect(bytes.sublist(bytes.length - 3), [0x1D, 0x56, 0x00]);
  });

  test('再印字には「再印字」と入り、ドロアは開かない', () async {
    await ReceiptPrinter.printReceipt(document, reprint: true);
    await printer.waitFor(1);
    expect(contains(printer.jobs.single, utf8.encode('（再印字）')), isTrue);
    expect(contains(printer.jobs.single, [27, 112, 0]), isFalse);
  });

  test('続けて印字しても、1件ずつ順番どおりに届く', () async {
    final results = await Future.wait([
      for (var i = 0; i < 5; i++)
        ReceiptPrinter.printReceipt({...document, 'store_name': 'S$i'}),
    ]);
    expect(results.every((r) => r.ok), isTrue);
    await printer.waitFor(5);
    for (var i = 0; i < 5; i++) {
      expect(contains(printer.jobs[i], utf8.encode('S$i')), isTrue);
    }
  });

  test('プリンターにつながらないときは失敗を返し、その後の印字もできる', () async {
    final port = ReceiptPrinter.portOverride;
    final closed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    ReceiptPrinter.portOverride = closed.port;
    await closed.close();
    expect(await ReceiptPrinter.printReceipt(document), PrintResult.failed);
    ReceiptPrinter.portOverride = port;
    expect(await ReceiptPrinter.printReceipt(document), PrintResult.printed);
  });

  test('プリンターが未設定なら、どこにも接続せずに知らせる', () async {
    FlutterSecureStorage.setMockInitialValues({});
    expect(
      await ReceiptPrinter.printReceipt(document),
      PrintResult.notConfigured,
    );
    expect(await ReceiptPrinter.openDrawer(), PrintResult.notConfigured);
    expect(printer.jobs, isEmpty);
  });

  test('ドロアを開くコマンドは設定に従う', () async {
    FlutterSecureStorage.setMockInitialValues({
      'PrinterIP': ' 127.0.0.1 ',
      'DrawerKickCommand': '27, 112, 1, 25, 250',
    });
    expect(await ReceiptPrinter.openDrawer(), PrintResult.printed);
    await printer.waitFor(1);
    expect(printer.jobs.single, [27, 112, 1, 25, 250]);
  });

  test('表せない文字だけを ? にして、同じ行の残りは印字する', () async {
    ReceiptPrinter.encoderOverride = (text) async => text.contains('😀')
        ? throw Exception('unsupported')
        : utf8.encode(text);
    expect(await ReceiptPrinter.encodeText('A😀パン¥1'), utf8.encode(r'A?パン\1'));
    // 変換そのものができなくても、英数字は印字する
    ReceiptPrinter.encoderOverride = (_) async => throw Exception('none');
    expect(await ReceiptPrinter.encodeText('A1パン'), ascii.encode('A1??'));
  });

  test('QRコードは、長い内容でも長さを正しく送る', () async {
    final url = 'https://example.com/r/${'x' * 300}';
    final bytes = await ReceiptPrinter.encode([ReceiptLine.qr(url)]);
    final length = url.length + 3;
    expect(
      contains(bytes, [
        0x1D, 0x28, 0x6B, length % 256, length ~/ 256, 0x31, 0x50, 0x30, //
        ...ascii.encode(url),
      ]),
      isTrue,
    );
  });

  test('ロゴは白黒のラスター画像にして、初期化のすぐ後に印字する', () async {
    // 10×2 の画像: 1行目は左半分が黒・右半分が透明、2行目は白
    final rgba = Uint8List(10 * 2 * 4);
    for (var x = 0; x < 10; x++) {
      final i = x * 4;
      if (x < 5) rgba.setAll(i, [0, 0, 0, 255]);
      rgba.setAll((10 + x) * 4, [255, 255, 255, 255]);
    }
    final logo = ReceiptLogo.rasterFromRgba(rgba, 10, 2);
    // 1行 2バイト（10ドット）× 2行
    expect(logo.sublist(3, 11), [0x1D, 0x76, 0x30, 0x00, 2, 0, 2, 0]);
    expect(logo.sublist(11, 15), [0xF8, 0x00, 0x00, 0x00]);

    ReceiptPrinter.encoderOverride = (text) async => utf8.encode(text);
    final bytes = await ReceiptPrinter.encode([
      const ReceiptLine('SHOP'),
    ], logo: logo);
    expect(bytes.sublist(11, 11 + logo.length), logo);
    expect(contains(bytes, utf8.encode('SHOP')), isTrue);
  });
}
