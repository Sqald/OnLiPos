// 返品・取消・レジのお金・在庫・勤怠・端末の登録の画面の流れ
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onlipos/cash/cash_close_view.dart';
import 'package:onlipos/cash/cash_pickup_view.dart';
import 'package:onlipos/inventory/inventory_inout_view.dart';
import 'package:onlipos/operations/attendance_view.dart';
import 'package:onlipos/operations/stocktake_view.dart';
import 'package:onlipos/operations/void_sale_view.dart';
import 'package:onlipos/receipt/receipt_printer.dart';
import 'package:onlipos/refund/return_refund_view.dart';
import 'package:onlipos/sale/offline_sale_repository.dart';
import 'package:onlipos/sale/receipt_issue_view.dart';
import 'package:onlipos/setup/setup_view.dart';
import 'package:onlipos/ui/key_field.dart';

import 'support/flow.dart';
import 'support/input.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final flow = FlowTester();
  setUpAll(flow.setUpAll);
  setUp(flow.setUp);

  // 画面のテンキーだけで、番号とPINを入れて確認する
  Future<void> authenticate(
    WidgetTester tester,
    Future<void> Function() settle,
    String code, {
    String button = '確認する',
  }) async {
    await settle();
    await tapPad(tester, code);
    await tester.tap(find.text(button).last);
    await tester.pump();
    await tapPad(tester, '1234');
    await tester.tap(find.text(button).last);
    await settle();
  }

  group('返品・取消', () {
    testWidgets('返品は2人をテンキーで確認し、サーバーの記録を印字する', (tester) async {
      flow.respond = (r) => switch (r.url.path.split('/').last) {
        'sale_by_receipt' => {
          'success': true,
          'sale': {'id': 1, 'receipt_number': 'R-1', 'total_amount': 300},
          'details': [
            {
              'id': 9,
              'product_name': '鮭おにぎり',
              'quantity': 2,
              'refundable_quantity': 2,
              'unit_price': 150,
              'refund_amounts': [150, 300],
            },
          ],
        },
        'refunds' => {
          'success': true,
          'refund_receipt_number': 'REFUND-R-1',
          'total_refund_amount': 150,
          'payments': [
            {'method': 0, 'amount': 150},
          ],
          'receipt': {...saleReceipt(150), 'kind': 'refund'},
        },
        _ => null,
      };
      await flow.run(tester, const ReturnRefundView(), (settle) async {
        await tester.tap(find.text('1人目を確認する'));
        await authenticate(tester, settle, '11');
        await tester.tap(find.text('2人目を確認する'));
        await authenticate(tester, settle, '11');
        expect(find.text('2人目は、別の人が確認してください'), findsOneWidget);
        await tester.tap(find.text('2人目を確認する'));
        await authenticate(tester, settle, '12');
        await typeInto(tester, keyField('レシート番号'), 'R-1');
        await pressEnter(tester);
        await settle();
        await tester.tap(find.byTooltip('1つ増やす'));
        await settle();
        await tester.ensureVisible(find.text('返品・返金する'));
        await tester.pump();
        await tester.tap(find.text('返品・返金する'));
        await settle();
        await tester.tap(find.text('返金する'));
        await settle();
        expect(find.textContaining('返金: 現金 ¥150'), findsOneWidget);
        final body = flow.bodyOf(flow.to('/refunds').single);
        expect(body['employee_ids'], [11, 12]);
      });
    });

    testWidgets('併用払いは返す方法ごとの金額を直して、会計し直せる', (tester) async {
      flow.respond = (r) => switch (r.url.path.split('/').last) {
        'sale_by_receipt' => {
          'success': true,
          'sale': {'id': 1, 'receipt_number': 'R-1', 'total_amount': 300},
          'details': [
            {
              'id': 9,
              'product_name': '鮭おにぎり',
              'quantity': 2,
              'refundable_quantity': 2,
              'unit_price': 150,
              'refund_amounts': [150, 300],
            },
          ],
        },
        'quote' => {
          'success': true,
          'refund_amount': 150,
          'new_total_amount': 150,
          'payments': [
            {'method': 1, 'amount': 150},
          ],
          'refundable': [
            {'method': 0, 'amount': 100},
            {'method': 1, 'amount': 200},
          ],
        },
        'refunds' => {
          'success': true,
          'refund_receipt_number': 'REFUND-R-1',
          'total_refund_amount': 300,
          'payments': [
            {'method': 1, 'amount': 300},
          ],
          'net_payments': [
            {'method': 0, 'amount': 50},
            {'method': 1, 'amount': 100},
          ],
          'receipt': {...saleReceipt(300), 'kind': 'refund'},
          'new_sale': {
            'receipt_number': 'R-2',
            'total_amount': 150,
            'next_receipt_sequence': 3,
            'receipt': saleReceipt(150),
          },
        },
        _ => null,
      };
      await flow.run(tester, const ReturnRefundView(), (settle) async {
        await tester.tap(find.text('1人目を確認する'));
        await authenticate(tester, settle, '11');
        await tester.tap(find.text('2人目を確認する'));
        await authenticate(tester, settle, '12');
        await typeInto(tester, keyField('レシート番号'), 'R-1');
        await pressEnter(tester);
        await settle();
        await tester.tap(find.byTooltip('1つ増やす'));
        await settle();
        await tester.ensureVisible(find.text('全額返金して、残りの商品を会計し直す'));
        await tester.pump();
        await tester.tap(find.text('全額返金して、残りの商品を会計し直す'));
        await settle();
        await tester.ensureVisible(find.text('返品・返金する'));
        await tester.pump();
        await tester.tap(find.text('返品・返金する'));
        await settle();
        await typeInto(tester, keyField('カードで返す金額'), '100');
        await settle();
        expect(find.text('あと ¥50'), findsOneWidget);
        await typeInto(tester, keyField('現金で返す金額'), '50');
        await settle();
        await tester.tap(find.text('返金する'));
        await settle();
        expect(find.textContaining('¥150 で会計し直しました'), findsOneWidget);
        final body = flow.bodyOf(flow.to('/refunds').single);
        expect(body['mode'], 'reissue');
        expect(body['payments'], [
          {'method': 0, 'amount': 50},
          {'method': 1, 'amount': 100},
        ]);
      });
    });

    testWidgets('取消は、理由がなければ進めず、同じ人の2回の確認を受け付けない', (tester) async {
      flow.respond = (r) => r.method == 'GET'
          ? {
              'success': true,
              'sales': [
                {
                  'id': 1,
                  'total_amount': 300,
                  'created_at': '12:00',
                  'receipt_number': 'R-1',
                  'employee_name': '山田',
                  'status': 'completed',
                  'voidable': true,
                },
              ],
            }
          : {'success': true};
      await flow.run(tester, const VoidSaleView(employeeId: 1), (settle) async {
        await tester.tap(find.text('取り消す'));
        await settle();
        expect(tester.testTextInput.hasAnyClients, isFalse);
        await tester.tap(find.text('次へ'));
        await settle();
        expect(find.text('取り消す理由を入力してください'), findsOneWidget);
        await tester.tap(find.text('取り消す'));
        await settle();
        await tester.enterText(find.byType(TextField), '打ち間違い');
        await tester.tap(find.text('次へ'));
        await authenticate(tester, settle, '11');
        await authenticate(tester, settle, '11');
        expect(find.text('2人目は、別の人が確認してください'), findsOneWidget);
        expect(flow.to('/void'), isEmpty);
      });
    });
  });

  group('レジのお金', () {
    testWidgets('精算のレポートが印字できなくても、精算は済んだと分かる', (tester) async {
      flow.respond = (r) => switch (r.url.path.split('/').last) {
        'cash_check_context' => {
          'success': true,
          'expected_amount': 10000,
          'last_amount': 10000,
        },
        'close_register' => {
          'success': true,
          'register_session': {'z_number': 3},
        },
        'register_report' => {'success': true, 'report_type': 'z'},
        _ => null,
      };
      ReceiptPrinter.portOverride = 1;
      addTearDown(() => ReceiptPrinter.portOverride = null);
      const view = CashCloseView(employeeId: 1, employeeName: '山田');
      await flow.run(tester, view, storage: {'PrinterIP': '127.0.0.1'}, (
        settle,
      ) async {
        await tapPad(tester, '1');
        expect(find.text('ぴったりです'), findsOneWidget);
        await tester.tap(find.text('精算を確定する'));
        await settle();
        await tester.tap(find.text('精算する'));
        await FlowTester.waitPrinter(tester, settle);
        expect(find.text('レジ精算が完了しました'), findsOneWidget);
        expect(find.textContaining('レポートを印字できませんでした'), findsOneWidget);
      });
    });

    testWidgets('過不足があると警告し、数え直しを選べる', (tester) async {
      flow.respond = (r) => switch (r.url.path.split('/').last) {
        'cash_check_context' => {
          'success': true,
          'expected_amount': 10000,
          'last_amount': 10000,
        },
        _ => null,
      };
      const view = CashCloseView(employeeId: 1, employeeName: '山田');
      await flow.run(tester, view, (settle) async {
        await tapPad(tester, '2');
        await tester.tap(find.text('精算を確定する'));
        await settle();
        expect(find.text('過不足があります'), findsOneWidget);
        expect(find.textContaining('¥10,000 多いです'), findsOneWidget);
        await tester.tap(find.text('もう一度数える'));
        await settle();
        expect(find.text('過不足があります'), findsNothing);
        expect(find.text('レジを精算しますか？'), findsNothing);
        expect(flow.to('close_register'), isEmpty);
      });
    });

    testWidgets('途中回収はテンキーで金額を入れる', (tester) async {
      flow.respond = (r) => {'success': true};
      const view = CashPickupView(employeeId: 1, employeeName: '山田');
      await flow.run(tester, view, (settle) async {
        await tapPad(tester, '05');
        for (var i = 0; i < 2; i++) {
          await tester.tap(find.text('00'));
          await tester.pump();
        }
        await tester.tap(find.text('回収を記録する'));
        await settle();
        expect(find.text('回収金額: ¥50,000'), findsOneWidget);
        await tester.tap(find.text('回収実行'));
        await settle();
        final body = flow.bodyOf(flow.to('cash_pickup').single);
        expect(body['amount'], 50000);
      });
    });
  });

  group('在庫・勤怠・領収書', () {
    testWidgets('入出庫: 数量 → 読み取り → 登録', (tester) async {
      flow.respond = (r) => {'success': true};
      await flow.run(tester, const InventoryInOutView(), (settle) async {
        await authenticate(tester, settle, '11', button: '開く');
        // 数量は、触れるとテンキーで置き換えられる
        await tester.tap(keyField('数量'));
        await settle();
        await tapPad(tester, '24');
        await tester.tap(find.text('決定'));
        await settle();
        await typeInto(tester, keyField('商品コード（バーコード）'), '4901');
        await pressEnter(tester);
        await settle();
        expect(find.text('24'), findsOneWidget);
        await tester.tap(find.text('1件を登録する'));
        await settle();
        final movement =
            (flow.bodyOf(flow.to('move').single)['movements'] as List).single
                as Map;
        expect(movement['jan_code'], '4901');
        expect(movement['quantity'], 24);
      });
    });

    testWidgets('棚卸: 読み取ると数の入力へ進み、続けて押しても1回だけ足す', (tester) async {
      flow.respond = (r) => r.method == 'GET'
          ? {
              'success': true,
              'stocktakes': [
                {'id': 1, 'name': '11月', 'items_count': 0},
              ],
            }
          : {'success': true, 'product_name': '鮭おにぎり', 'counted_quantity': 12};
      await flow.run(tester, const StocktakeView(employeeId: 1), (
        settle,
      ) async {
        await tester.tap(find.text('11月'));
        await settle();
        await typeKeys(tester, '4901');
        await pressEnter(tester);
        await typeKeys(tester, '12');
        await tester.tap(find.text('登録する'));
        await tester.tap(find.text('登録する'));
        await settle();
        final posts = flow.requests.where((r) => r.method != 'GET').toList();
        expect(posts.length, 1);
        expect(flow.bodyOf(posts.single)['quantity'], 12);
        // 次の商品を続けて読み取れる
        await typeKeys(tester, '4902');
        final field = tester.widget<KeyField>(keyField('商品コード（バーコード）'));
        expect(field.controller.text, '4902');
      });
    });

    testWidgets('勤怠: テンキーだけで、2人続けて打刻できる', (tester) async {
      flow.respond = (r) => r.method == 'GET'
          ? {'success': true, 'attendances': <Object>[]}
          : {'success': true, 'employee_name': '山田'};
      await flow.run(tester, const AttendanceView(), (settle) async {
        for (final code in ['11', '12']) {
          await tapPad(tester, code);
          await tester.tap(keyField('PIN（暗証番号）'));
          await tester.pump();
          await tapPad(tester, '1234');
          await tester.tap(find.text('出勤'));
          await settle();
        }
        final punches = flow.requests.where((r) => r.method == 'POST');
        expect(punches.map((r) => flow.bodyOf(r)['code']), ['11', '12']);
        expect(punches.map((r) => flow.bodyOf(r)['pin']), ['1234', '1234']);
      });
    });

    testWidgets('領収書が印字できないときは、画面を閉じずに知らせる', (tester) async {
      flow.respond = (r) => r.url.path.endsWith('sale_by_receipt')
          ? {
              'success': true,
              'sale': {
                'id': 1,
                'receipt_number': 'R-1',
                'total_amount': 300,
                'created_at': '2026-11-24T03:00:00Z',
              },
            }
          : {
              'success': true,
              'reissue': false,
              'receipt': {'total_amount': 300},
            };
      const view = ReceiptIssueView(operatorName: '山田', operatorId: 1);
      await flow.run(tester, view, (settle) async {
        await typeKeys(tester, 'R-1');
        await pressEnter(tester);
        await settle();
        await tester.tap(find.text('領収書を印刷する'));
        await settle();
        expect(find.textContaining('領収書を印字できませんでした'), findsOneWidget);
        expect(find.text('領収書を印刷する'), findsOneWidget);
      });
    });
  });

  group('端末の登録', () {
    Future<void> fill(WidgetTester tester) async {
      const values = {
        '企業ID': 'shop',
        '店舗ID': 'store',
        '端末ID': '100',
        'パスワード': '123456',
      };
      for (final e in values.entries) {
        await tester.enterText(
          find.byWidgetPredicate(
            (w) => w is TextField && w.decoration?.labelText == e.key,
          ),
          e.value,
        );
      }
    }

    testWidgets('登録できない理由（期限切れなど）をそのまま知らせる', (tester) async {
      flow.respond = (r) => {'success': false, 'message': 'パスワードの有効期限が切れています'};
      await flow.run(tester, const SetupPage(title: '初期設定'), (settle) async {
        await fill(tester);
        await tester.tap(find.text('この端末を登録する'));
        await settle();
        expect(find.text('パスワードの有効期限が切れています'), findsOneWidget);
      });
    });

    testWidgets('未送信の会計が残っている間は、別の端末として登録しない', (tester) async {
      flow.respond = (_) => const SocketException('down');
      await tester.runAsync(
        () => OfflineSaleRepository().enqueue('R', {
          'sale': {'total_amount': 1},
        }),
      );
      await flow.run(tester, const SetupPage(title: '初期設定'), (settle) async {
        await fill(tester);
        await tester.tap(find.text('この端末を登録する'));
        await settle();
        expect(find.textContaining('未送信の会計が1件あります'), findsOneWidget);
        expect(flow.to('pos_devices/login'), isEmpty);
      });
    });
  });
}
