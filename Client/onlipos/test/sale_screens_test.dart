// 会計・ジャーナルの画面の流れ（二重の操作、通信や印刷の失敗を含む）
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:onlipos/journal/journal_detail_view.dart';
import 'package:onlipos/product/catalog_service.dart';
import 'package:onlipos/product/database_service.dart';
import 'package:onlipos/product/product.dart';
import 'package:onlipos/receipt/receipt_layout.dart';
import 'package:onlipos/receipt/receipt_preview.dart';
import 'package:onlipos/receipt/receipt_printer.dart';
import 'package:onlipos/sale/cart_panel.dart';
import 'package:onlipos/sale/cart_pricing.dart';
import 'package:onlipos/sale/host_waiting_view.dart';
import 'package:onlipos/sale/offline_sale_repository.dart';
import 'package:onlipos/sale/payment_view.dart';
import 'package:onlipos/sale/sale_list_view.dart';
import 'package:onlipos/sale/sale_scan_view.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onlipos/ui/app_session.dart';
import 'package:onlipos/ui/status_footer.dart';

import 'support/flow.dart';
import 'support/input.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final flow = FlowTester();
  setUpAll(flow.setUpAll);
  setUp(flow.setUp);

  SaleScanView scan([List<ScannedItem> items = const []]) => SaleScanView(
    operatorName: '山田',
    operatorId: 1,
    storeMode: 'retail',
    initialItems: items,
  );
  PaymentView payment([String? note]) => PaymentView(
    operatorName: '山田',
    operatorId: 1,
    items: [riceItem(quantity: 2)],
    pricing: const CartPricing(),
    extraInfo: note,
  );
  Object? accept(http.Request r) => r.url.path.endsWith('/sales')
      ? {
          'success': true,
          'receipt_number': 'shop-store-7-00000012',
          'next_receipt_sequence': 13,
          'receipt': saleReceipt(300),
        }
      : null;

  group('会計', () {
    testWidgets('読み取った商品を足し、同じ商品はまとめる', (tester) async {
      await flow.run(tester, scan(), (settle) async {
        for (var i = 0; i < 2; i++) {
          await typeKeys(tester, '4901');
          await pressEnter(tester);
          await settle();
        }
        expect(find.text('鮭おにぎり'), findsOneWidget);
        expect(find.text('2 点'), findsOneWidget);
      });
    });

    testWidgets('量り売りは重さを入力し、数量は増やせない', (tester) async {
      await flow.run(tester, scan(), (settle) async {
        await typeKeys(tester, '4902');
        await pressEnter(tester);
        await settle();
        await tapPad(tester, '350');
        await tester.tap(find.text('登録する'));
        await settle();
        expect(find.text('¥1,393'), findsWidgets);
        final stepper = tester.widget<QuantityStepper>(
          find.byType(QuantityStepper),
        );
        expect(stepper.onPlus, isNull);
      });
    });

    testWidgets('一覧の画面でも、読み取って足せる', (tester) async {
      const view = SaleListView(operatorName: '山田', operatorId: 1);
      await flow.run(tester, view, (settle) async {
        await typeKeys(tester, '4901');
        await pressEnter(tester);
        await settle();
        expect(find.text('1 点'), findsOneWidget);
        await typeKeys(tester, '9999');
        await pressEnter(tester);
        await settle();
        expect(find.text('商品が見つかりません（9999）'), findsOneWidget);
      });
    });

    testWidgets('一覧で選んだ色・サイズ違いは、行に出て取り消せる', (tester) async {
      await tester.runAsync(() async {
        final db = await DatabaseService.instance.database;
        for (final (id, size) in [(4, 'M'), (5, 'L')]) {
          await db.insert('products', {
            ...Product(
              id: id,
              code: '490$id',
              name: 'シャツ $size',
              price: 1000,
              taxRate: 10,
              variantGroup: 'シャツ',
              variantName: size,
            ).toMap(),
            'status': 'active',
          });
        }
        CatalogService.instance.invalidate();
      });
      addTearDown(() async {
        await tester.runAsync(() async {
          final db = await DatabaseService.instance.database;
          await db.delete('products', where: 'id IN (4, 5)');
          CatalogService.instance.invalidate();
        });
      });
      const view = SaleListView(operatorName: '山田', operatorId: 1);
      await flow.run(tester, view, (settle) async {
        for (final tiles in [false, true]) {
          if (tiles) {
            await tester.tap(find.byTooltip('大きいボタンで表示する'));
            await settle();
          }
          await tester.tap(find.text('シャツ'));
          await settle();
          await tester.tap(find.textContaining('L　'));
          await settle();
          expect(find.text('シャツ L'), findsOneWidget);
          expect(find.text('1 点'), findsOneWidget);
          await tester.tap(find.byTooltip('1つ減らす').first);
          await settle();
          expect(find.text('シャツ L'), findsNothing);
          expect(find.text('0 点'), findsOneWidget);
        }
      });
    });

    testWidgets('一覧はカテゴリの階層でたどれ、大きいボタンでも選べる', (tester) async {
      await tester.runAsync(() async {
        final db = await DatabaseService.instance.database;
        await db.insert('products', {
          ...Product(
            id: 3,
            code: '4903',
            name: '豚ばら',
            price: 280,
            taxRate: 8,
            categoryId: 12,
          ).toMap(),
          'status': 'active',
        });
        await db.insert('catalog_meta', {
          'key': 'categories',
          'value': jsonEncode([
            {'id': 11, 'name': '食品', 'parent_id': null, 'display_order': 0},
            {'id': 12, 'name': '精肉', 'parent_id': 11, 'display_order': 0},
          ]),
        });
        CatalogService.instance.invalidate();
      });
      addTearDown(() async {
        await tester.runAsync(() async {
          final db = await DatabaseService.instance.database;
          await db.delete('products', where: 'id = 3');
          await db.delete('catalog_meta', where: "key = 'categories'");
          CatalogService.instance.invalidate();
        });
      });
      const view = SaleListView(operatorName: '山田', operatorId: 1);
      await flow.run(tester, view, (settle) async {
        expect(find.text('鮭おにぎり'), findsOneWidget);
        await tester.tap(find.text('食品'));
        await settle();
        await tester.tap(find.text('精肉'));
        await settle();
        expect(find.text('豚ばら'), findsOneWidget);
        expect(find.text('鮭おにぎり'), findsNothing);
        await tester.tap(find.text('すべて'));
        await settle();
        expect(find.text('鮭おにぎり'), findsOneWidget);

        await tester.tap(find.byTooltip('大きいボタンで表示する'));
        await settle();
        await tester.tap(find.text('豚ばら'));
        await settle();
        expect(find.text('1 点　−'), findsOneWidget);
        expect(find.text('1 点'), findsOneWidget);
      });
    });

    testWidgets('割り当てたキーで、商品を足して会計へ進める', (tester) async {
      final bindings = jsonEncode([
        {
          'usage': PhysicalKeyboardKey.f9.usbHidUsage,
          'label': 'F9',
          'action': 'product:4901',
        },
        {
          'usage': PhysicalKeyboardKey.f10.usbHidUsage,
          'label': 'F10',
          'action': 'subtotal',
        },
      ]);
      await flow.run(tester, scan(), storage: {'KeyBindings': bindings}, (
        settle,
      ) async {
        await settle();
        for (var i = 0; i < 2; i++) {
          await tester.sendKeyEvent(
            LogicalKeyboardKey.f9,
            physicalKey: PhysicalKeyboardKey.f9,
          );
          await settle();
        }
        expect(find.text('鮭おにぎり'), findsOneWidget);
        expect(find.text('2 点'), findsOneWidget);
        await tester.sendKeyEvent(
          LogicalKeyboardKey.f10,
          physicalKey: PhysicalKeyboardKey.f10,
        );
        await settle();
        expect(find.byType(PaymentView), findsOneWidget);
      });
    });

    testWidgets('店内飲食の値段変更は、店内の価格をもとにする', (tester) async {
      await flow.run(tester, scan([riceItem(eatIn: true)]), (settle) async {
        await tester.tap(find.byTooltip('値段を変える'));
        await settle();
        expect(find.text('元の値段 ¥160 にする'), findsOneWidget);
        await tester.tap(find.text('金額を入力して変える'));
        await settle();
        await tapPad(tester, '150');
        await tester.tap(find.text('この値段にする'));
        await settle();
        expect(find.text('値段を変更'), findsOneWidget);
        expect(find.text('¥150'), findsWidgets);
      });
    });

    testWidgets('続けて2回押しても、保留は1件だけ', (tester) async {
      flow.respond = (r) => r.url.path.endsWith('hold_orders')
          ? flow.json({'success': true, 'hold_number': 5}, 201)
          : null;
      await flow.run(tester, scan([riceItem(quantity: 2)]), (settle) async {
        await tester.tap(find.text('保留する'));
        await tester.tap(find.text('保留する'));
        await settle();
        expect(flow.to('hold_orders').length, 1);
        expect(find.text('保留番号 5 で保留しました'), findsOneWidget);
      });
    });

    testWidgets('一覧の画面でも保留でき、呼び出すと商品が戻る', (tester) async {
      Map<String, dynamic>? held;
      flow.respond = (r) {
        if (!r.url.path.contains('hold_orders')) return null;
        if (r.method == 'POST') {
          held = flow.bodyOf(r);
          return flow.json({'success': true, 'hold_number': 5}, 201);
        }
        final entry = {...?held, 'hold_number': 5};
        return r.method == 'GET'
            ? flow.json([
                {...entry, 'created_at': '2026-01-01T10:00:00Z'},
              ])
            : flow.json({...entry, 'success': true});
      };
      const view = SaleListView(operatorName: '山田', operatorId: 1);
      await flow.run(tester, view, (settle) async {
        await typeKeys(tester, '4901');
        await pressEnter(tester);
        await settle();
        await tester.tap(
          find.byTooltip('保留する').evaluate().isEmpty
              ? find.text('保留する')
              : find.byTooltip('保留する'),
        );
        await settle();
        expect(find.text('0 点'), findsOneWidget);
        await tester.tap(
          find.byTooltip('保留を呼び出す').evaluate().isEmpty
              ? find.text('保留を呼び出す')
              : find.byTooltip('保留を呼び出す'),
        );
        await settle();
        await tester.tap(find.text('担当: 山田').last);
        await settle();
        expect(find.text('1 点'), findsOneWidget);
      });
    });

    testWidgets('現金: お預かりを送り、お釣りを出す', (tester) async {
      flow.respond = accept;
      await flow.run(tester, payment('卓 3'), (settle) async {
        // 続けて押しても、お預かりの画面は1つだけ
        await tester.tap(find.text('現金でお会計'));
        await tester.tap(find.text('現金でお会計'), warnIfMissed: false);
        await settle();
        expect(
          find.byType(CashTenderView, skipOffstage: false),
          findsOneWidget,
        );
        await tapPad(tester, '1');
        await tester.tap(find.text('00'));
        await tester.pump();
        await tapPad(tester, '0');
        await tester.tap(find.text('会計を完了する'));
        await settle();
        expect(find.text('¥700'), findsWidgets);
        await tester.tap(find.text('次のお客様へ'));
        await settle();
        expect(find.text('会計が完了しました'), findsOneWidget);
        final body = flow.bodyOf(flow.to('/sales').single);
        expect(body['tendered_amount'], 1000);
        expect(body['receipt_note'], '卓 3');
        expect(body['local_next_receipt_sequence'], 12);
        expect(body.containsKey('printed_receipt'), isFalse);
      });
    });

    testWidgets('記録を返さない以前のサーバーでも、端末で作って印字する', (tester) async {
      flow.respond = (r) => {
        'success': true,
        'receipt_number': 'shop-store-7-00000012',
        'next_receipt_sequence': 13,
      };
      final received = <int>[];
      final server = (await tester.runAsync(
        () => ServerSocket.bind(InternetAddress.loopbackIPv4, 0),
      ))!;
      server.listen((s) => s.listen(received.addAll, onDone: s.destroy));
      ReceiptPrinter.portOverride = server.port;
      addTearDown(() {
        ReceiptPrinter.portOverride = null;
        server.close();
      });
      await flow.run(tester, payment(), storage: {'PrinterIP': '127.0.0.1'}, (
        settle,
      ) async {
        await tester.tap(find.text('現金でお会計'));
        await settle();
        await tester.tap(find.text('ちょうど'));
        await tester.pump();
        await tester.tap(find.text('会計を完了する'));
        for (var i = 0; i < 4; i++) {
          await settle();
        }
        final text = utf8.decode(received, allowMalformed: true);
        expect(text, contains('見本店'));
        expect(text, contains('shop-store-7-00000012'));
        expect(text, contains(r'合計  \300'));
      });
    });

    testWidgets('お預かりの入力をやめると、支払い方法を選ぶところに戻る', (tester) async {
      await flow.run(tester, payment(), (settle) async {
        await tester.tap(find.text('現金でお会計'));
        await settle();
        await tester.tap(find.text('戻る').last);
        await settle();
        expect(find.text('お支払い方法を選んでください'), findsOneWidget);
        expect(flow.requests, isEmpty);
      });
    });

    testWidgets('カードと現金を組み合わせられる', (tester) async {
      flow.respond = accept;
      await flow.run(tester, payment(), (settle) async {
        await tester.tap(find.text('カード'));
        await settle();
        await tapPad(tester, '1');
        await tester.tap(find.text('00'));
        await tester.pump();
        await tester.tap(find.text('決定'));
        await settle();
        await tester.tap(find.text('支払い完了を確認した'));
        await settle();
        await tester.tap(find.text('残りを現金でお会計'));
        await settle();
        await tester.tap(find.text('ちょうど'));
        await tester.pump();
        await tester.tap(find.text('会計を完了する'));
        await settle();
        final body = flow.bodyOf(flow.to('/sales').single);
        expect(
          (body['payments'] as List).map(
            (p) => (p as Map)['method'] * 1000 + p['amount'],
          ),
          [1100, 200],
        );
        expect(body['tendered_amount'], 200);
      });
    });

    testWidgets('合計からの割引をテンキーで入力できる', (tester) async {
      await flow.run(tester, payment(), (settle) async {
        await tester.tap(find.text('合計から割引'));
        await settle();
        expect(tester.testTextInput.hasAnyClients, isFalse);
        await tester.tap(find.text('割引する'));
        await settle();
        expect(find.text('金額を入力してください'), findsOneWidget);
        await tapPad(tester, '50');
        await tester.tap(find.text('割引する'));
        await settle();
        expect(find.text('¥250'), findsWidgets);
      });
    });

    testWidgets('印字できなかったときは知らせる（会計は登録済み）', (tester) async {
      flow.respond = accept;
      ReceiptPrinter.portOverride = 1;
      addTearDown(() => ReceiptPrinter.portOverride = null);
      await flow.run(tester, payment(), storage: {'PrinterIP': '127.0.0.1'}, (
        settle,
      ) async {
        await tester.tap(find.text('現金でお会計'));
        await settle();
        await tester.tap(find.text('ちょうど'));
        await tester.pump();
        await tester.tap(find.text('会計を完了する'));
        var shown = false;
        for (var i = 0; i < 12 && !shown; i++) {
          await settle();
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 400)),
          );
          shown = find.textContaining('レシートを印字できませんでした').evaluate().isNotEmpty;
        }
        expect(shown, isTrue);
      });
    });

    testWidgets('通信できないときは、印字した内容と一緒に保存する', (tester) async {
      flow.respond = (_) => const SocketException('down');
      await flow.run(tester, payment('卓 3'), (settle) async {
        await tester.tap(find.text('現金でお会計'));
        await settle();
        await tester.tap(find.text('¥1,000'));
        await tester.pump();
        await tester.tap(find.text('会計を完了する'));
        await settle();
        await tester.tap(find.text('次のお客様へ'));
        await settle();
        final rows = await tester.runAsync(OfflineSaleRepository().getPending);
        final payload = jsonDecode(
          rows!.single['payload'] as String,
        ) as Map<String, dynamic>;
        final printed = payload['printed_receipt'] as Map<String, dynamic>;
        final sale = payload['sale'] as Map<String, dynamic>;
        expect(printed['receipt_number'], 'shop-store-7-00000012');
        expect(sale['receipt_number'], printed['receipt_number']);
        expect(printed['tendered'], 1000);
        expect(printed['change'], 700);
        expect(printed['note'], '卓 3');
        expect(printed['issued_at'], sale['sold_at']);
        final next = await const FlutterSecureStorage().read(
          key: 'NextReceiptSequence',
        );
        expect(next, '13');
      });
    });
  });

  group('ホスト機', () {
    testWidgets('受け取った転送は会計をやめると戻す', (tester) async {
      flow.respond = (r) {
        if (r.url.path.endsWith('/transfer_orders') && r.method == 'GET') {
          return {
            'success': true,
            'transfer_orders': [
              {
                'id': 7,
                'operator_name': '佐藤',
                'operator_id': 2,
                'total_amount': 300,
                'item_count': 2,
                'table_number': null,
                'created_at': '2026-12-04T12:00:00+09:00',
              },
            ],
          };
        }
        if (r.url.path.endsWith('/transfer_orders/7') && r.method == 'DELETE') {
          return {
            'success': true,
            'transfer_order': {
              'id': 7,
              'operator_name': '佐藤',
              'operator_id': 2,
              'total_amount': 300,
              'table_number': null,
              'items': [riceItem(quantity: 2).toJson()],
            },
          };
        }
        return {'success': true};
      };
      const view = HostWaitingView(operatorName: '山田', operatorId: 1);
      await flow.run(tester, view, (settle) async {
        await settle();
        await tester.tap(find.text('受け取る').first);
        await settle();
        await tester.tap(find.text('受け取る').last);
        await settle();
        final claim = flow.to('/transfer_orders/7').single;
        expect(claim.url.queryParameters['claim'], '1');
        expect(find.text('鮭おにぎり'), findsOneWidget);
        await tester.tap(find.text('すべて取り消す'));
        await settle();
        await tester.tap(find.text('すべて取り消す').last);
        await settle();
        await tester.state<NavigatorState>(find.byType(Navigator)).maybePop();
        await settle();
        expect(flow.to('/transfer_orders/7/release'), hasLength(1));
      });
    });
  });

  group('練習モード', () {
    setUp(() => AppSession.instance.setTraining(true));
    tearDown(() => AppSession.instance.setTraining(false));

    testWidgets('練習の会計は「練習」と送り、番号を進めない', (tester) async {
      flow.respond = (r) => {
        'success': true,
        'training': true,
        'receipt_number': '練習',
        'next_receipt_sequence': null,
        'receipt': saleReceipt(300),
      };
      await flow.run(tester, payment(), (settle) async {
        await tester.tap(find.text('現金でお会計'));
        await settle();
        await tester.tap(find.text('¥1,000'));
        await tester.pump();
        await tester.tap(find.text('会計を完了する'));
        await settle();
        await tester.tap(find.text('次のお客様へ'));
        await settle();
        expect(find.text('練習の会計が完了しました（売上には計上されません）'), findsOneWidget);
        expect(flow.bodyOf(flow.to('/sales').single)['training'], isTrue);
        final next = await const FlutterSecureStorage().read(
          key: 'NextReceiptSequence',
        );
        expect(next, '12');
      });
    });

    testWidgets('通信できなくても、練習の会計は端末に保存しない', (tester) async {
      flow.respond = (_) => const SocketException('down');
      await flow.run(tester, payment(), (settle) async {
        await tester.tap(find.text('現金でお会計'));
        await settle();
        await tester.tap(find.text('¥1,000'));
        await tester.pump();
        await tester.tap(find.text('会計を完了する'));
        await settle();
        await tester.tap(find.text('次のお客様へ'));
        await settle();
        final rows = await tester.runAsync(OfflineSaleRepository().getPending);
        expect(rows, isEmpty);
      });
    });

    testWidgets('練習中は画面の上に帯を出す', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(home: Scaffold(body: TrainingBanner())),
      );
      expect(find.text('練習モード　会計は売上に計上されません'), findsOneWidget);
      AppSession.instance.setTraining(false);
      await tester.pump();
      expect(find.text('練習モード　会計は売上に計上されません'), findsNothing);
    });

    test('レシートの最初と最後に「練習」と入れる', () {
      final lines = ReceiptPrinter.trainingLines([const ReceiptLine('SHOP')]);
      expect(lines.map((l) => l.text), [
        '＊＊ 練習 ＊＊',
        '売上には計上されません',
        'SHOP',
        '＊＊ 練習 ＊＊',
      ]);
    });
  });

  group('ジャーナル', () {
    final document = {
      ...saleReceipt(500),
      'lines': [
        {
          'code': 'A',
          'name': 'パン',
          'quantity': 2,
          'unit_price': 250,
          'subtotal': 500,
          'tax_rate': 8,
        },
      ],
      'tendered': 1000,
      'change': 500,
    };
    Object? detail(http.Request r) => r.url.path.contains('/journals/')
        ? {
            'success': true,
            'entry': {
              'id': 1,
              'entry_type': 'sale',
              'receipt_number': 'shop-store-7-00000012',
              'printed_at': '2026-11-24T12:34:56+09:00',
              'pos_name': 'レジ1',
              'payload': <String, dynamic>{},
              'receipt': document,
            },
          }
        : null;
    const view = JournalDetailView(
      employeeId: 1,
      summary: {'id': 1, 'entry_type': 'sale'},
    );

    testWidgets('画面に、印字したレシートと同じ内容を出す', (tester) async {
      flow.respond = detail;
      await flow.run(tester, view, (settle) async {
        for (final line in ReceiptLayout.lines(document)) {
          if (line.text.isEmpty || identical(line, ReceiptLine.rule)) continue;
          expect(
            find.descendant(
              of: find.byType(ReceiptPreview),
              matching: find.text(line.text),
            ),
            findsWidgets,
            reason: line.text,
          );
        }
      });
    });

    testWidgets('再印字は、画面と同じ内容に「再印字」を付けて送る', (tester) async {
      flow.respond = detail;
      final received = <int>[];
      final server = (await tester.runAsync(
        () => ServerSocket.bind(InternetAddress.loopbackIPv4, 0),
      ))!;
      server.listen((s) => s.listen(received.addAll, onDone: s.destroy));
      ReceiptPrinter.portOverride = server.port;
      addTearDown(() {
        ReceiptPrinter.portOverride = null;
        server.close();
      });
      await flow.run(tester, view, storage: {'PrinterIP': '127.0.0.1'}, (
        settle,
      ) async {
        await tester.tap(find.text('もう一度印刷する'));
        for (var i = 0; i < 4; i++) {
          await settle();
        }
        expect(find.text('再印字しました'), findsOneWidget);
        final text = utf8.decode(received, allowMalformed: true);
        for (final part in [
          '（再印字）',
          'A  パン ※',
          r'現金  \500',
          r'お釣り  \500',
          '2026-11-24 12:34:56',
        ]) {
          expect(text, contains(part));
        }
      });
    });

    testWidgets('プリンターが使えないのに「再印字しました」と出さない', (tester) async {
      flow.respond = detail;
      await flow.run(tester, view, (settle) async {
        await tester.tap(find.text('もう一度印刷する'));
        await settle();
        expect(find.text('レシートプリンターが設定されていません'), findsOneWidget);
        expect(find.text('再印字しました'), findsNothing);
      });
    });
  });
}
