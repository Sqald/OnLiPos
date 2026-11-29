// 画面の流れのテストの土台（仮のサーバー・端末の設定）
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onlipos/product/database_service.dart';
import 'package:onlipos/product/product.dart';
import 'package:onlipos/receipt/receipt_printer.dart';
import 'package:onlipos/sale/sale_item.dart';
import 'package:onlipos/ui/app_theme.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

final rice = Product(
  id: 1,
  code: '4901',
  name: '鮭おにぎり',
  price: 150,
  taxRate: 8,
  eatInPrice: 160,
  eatInTaxRate: 10,
);
final meat = Product(
  id: 2,
  code: '4902',
  name: '牛こま',
  price: 398,
  taxRate: 8,
  soldByWeight: true,
);

ScannedItem riceItem({int quantity = 1, bool eatIn = false}) =>
    ScannedItem(product: rice, quantity: quantity, eatIn: eatIn);

class FlowTester {
  final requests = <http.Request>[];
  Object? Function(http.Request request) respond = (_) => null;

  Map<String, dynamic> bodyOf(http.Request r) =>
      jsonDecode(r.body) as Map<String, dynamic>;

  Iterable<http.Request> to(String path) =>
      requests.where((r) => r.url.path.endsWith(path));

  Future<void> setUpAll() async {
    final dir = Directory.systemTemp.createTempSync('onlipos_flows');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => dir.path,
        );
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
    final db = await DatabaseService.instance.database;
    for (final p in [rice, meat]) {
      await db.insert('products', {...p.toMap(), 'status': 'active'});
    }
  }

  Future<void> setUp() async {
    requests.clear();
    respond = (_) => null;
    final db = await DatabaseService.instance.database;
    await db.delete('offline_sales_queue');
    ReceiptPrinter.encoderOverride = (t) async => utf8.encode(t);
  }

  http.Response json(Object body, [int status = 200]) => http.Response.bytes(
    utf8.encode(jsonEncode(body)),
    status,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );

  /// 担当者の認証には、番号をそのまま担当者IDとして応答する
  http.Response _answer(http.Request request) {
    requests.add(request);
    if (request.url.path.endsWith('verify_employee')) {
      final id = int.parse('${bodyOf(request)['code']}');
      return json({
        'success': true,
        'employee_id': id,
        'employee_name': '担当$id',
        'approval_token': 't$id',
        'approval_permission': bodyOf(request)['permission'],
      });
    }
    final result = respond(request);
    if (result is Exception) throw result;
    if (result is http.Response) return result;
    return json(
      result ?? {'success': false, 'message': 'なし'},
      result == null ? 404 : 200,
    );
  }

  Future<void> run(
    WidgetTester tester,
    Widget page,
    Future<void> Function(Future<void> Function() settle) body, {
    Map<String, String> storage = const {},
  }) => http.runWithClient(() async {
    ReceiptPrinter.resetQueue();
    FlutterSecureStorage.setMockInitialValues({
      'AccessUrl': 'https://pos.example.com',
      'LoginToken': 'token',
      'StoreName': '見本店',
      'ReceiptPosId': '7',
      'ReceiptUserLoginName': 'shop',
      'ReceiptStoreAsciiName': 'store',
      'NextReceiptSequence': '12',
      ...storage,
    });
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () =>
                  Navigator.of(context)
                      .push(MaterialPageRoute<void>(builder: (_) => page)),
              child: const Text('メニュー'),
            ),
          ),
        ),
      ),
    );
    Future<void> settle() async {
      for (var i = 0; i < 10; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
    }

    await tester.tap(find.text('メニュー'));
    await settle();
    await body(settle);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 8));
  }, () => MockClient((request) async => _answer(request)));

  /// プリンターの応答（接続の失敗を含む）を待つ
  static Future<void> waitPrinter(
    WidgetTester tester,
    Future<void> Function() settle,
  ) async {
    for (var i = 0; i < 8; i++) {
      await settle();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 500)),
      );
    }
    await settle();
  }
}

Map<String, dynamic> saleReceipt(int total) => {
  'kind': 'sale',
  'store_name': 'サーバーの店名',
  'receipt_number': 'shop-store-7-00000012',
  'issued_at': '2026-11-24T12:34:56+09:00',
  'lines': <Map<String, dynamic>>[],
  'discounts': <Map<String, dynamic>>[],
  'tax_breakdown': <Map<String, dynamic>>[],
  'payments': [
    {'method': 0, 'amount': total},
  ],
  'total_amount': total,
  'subtotal_ex_tax': 0,
  'tax_amount': 0,
};
