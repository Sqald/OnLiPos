// 印字の並びが、サーバー（ReceiptLayout）と同じになることを確認する
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:onlipos/product/product.dart';
import 'package:onlipos/receipt/receipt_document.dart';
import 'package:onlipos/receipt/receipt_layout.dart';
import 'package:onlipos/receipt/slips.dart';
import 'package:onlipos/sale/cart_pricing.dart';
import 'package:onlipos/sale/sale_item.dart';

void main() {
  final file = File(
    '../../Server/onlipos/test/fixtures/files/receipt_layouts.json',
  );
  for (final sample in (jsonDecode(
    file.readAsStringSync(),
  ) as List<dynamic>).cast<Map<String, dynamic>>()) {
    test('印字の並び: ${sample['name']}', () {
      final lines = ReceiptLayout.lines(
        sample['document'] as Map<String, dynamic>,
        reprint: sample['reprint'] as bool,
      );
      expect(lines.map((l) => l.toJson()).toList(), sample['lines']);
    });
  }

  ReceiptDocument local(
    List<ScannedItem> items, {
    List<({int method, int amount})>? payments,
    int? tendered,
  }) {
    final quote = const CartPricing().quote(items);
    return ReceiptDocuments.localSale(
      storeName: '見本店',
      receiptNumber: 'a-b-1-00000001',
      issuedAt: DateTime(2026, 11, 24, 12, 34, 56),
      invoiceNumber: 'T1',
      quote: quote,
      discounts: const [],
      payments: payments ?? [(method: 0, amount: quote.total)],
      tendered: tendered,
      note: '卓 3',
    );
  }

  final rice = Product(id: 1, code: 'A', name: '鮭おにぎり', price: 150, taxRate: 8);

  test('端末で作る記録は、サーバーの記録と同じ項目を持つ', () {
    final server =
        ((jsonDecode(file.readAsStringSync()) as List<dynamic>).first
                as Map<String, dynamic>)['document']
            as Map<String, dynamic>;
    final document = local([ScannedItem(product: rice, quantity: 2)]);
    expect(document.keys.toSet(), server.keys.toSet());
    for (final key in ['lines', 'payments', 'tax_breakdown']) {
      expect(
        ((document[key] as List).first as Map).keys.toSet(),
        ((server[key] as List).first as Map).keys.toSet(),
        reason: key,
      );
    }
    // そのままJSONで送り、保存できる
    expect(jsonDecode(jsonEncode(document)), document);
  });

  test('お預かりは、現金の支払いがあり足りているときだけ載せる', () {
    final items = [ScannedItem(product: rice, quantity: 2)];
    expect(local(items, tendered: 1000)['change'], 700);
    expect(local(items, tendered: 100)['tendered'], isNull);
    final card = local(
      items,
      payments: [(method: 1, amount: 300)],
      tendered: 1000,
    );
    expect(card['tendered'], isNull);
    final split = local(
      items,
      payments: [(method: 1, amount: 100), (method: 0, amount: 200)],
      tendered: 500,
    );
    expect(split['change'], 300);
  });

  test('値引き・量り売り・オプションの明細', () {
    final meat = Product(
      id: 2,
      code: 'W',
      name: '肉',
      price: 398,
      taxRate: 8,
      soldByWeight: true,
    );
    final lines =
        (local([
                  ScannedItem(
                    product: rice,
                    overridePrice: 100,
                    discountReason: '見切り',
                  ),
                  ScannedItem(product: meat, weightGrams: 350),
                ])['lines']
                as List)
            .cast<Map<String, dynamic>>();
    expect(lines[0]['original_unit_price'], 150);
    expect(lines[0]['discount_reason'], '見切り');
    expect(lines[1]['weight_grams'], 350);
    expect(lines[1]['subtotal'], 1393);
    expect(lines[1]['original_unit_price'], isNull);
  });

  test('以前の形式のジャーナルでも、支払方法は名前で表示する', () {
    final document = ReceiptDocuments.fromLegacyEntry({
      'entry_type': 'sale',
      'receipt_number': 'R-1',
      'printed_at': '2026-11-24T12:34:56+09:00',
      'payload': {
        'store_name': '見本店',
        'total_amount': 500,
        'subtotal_ex_tax': 455,
        'tax_amount': 45,
        'details': [
          {
            'product_name': '品',
            'quantity': 1,
            'unit_price': 500,
            'subtotal': 500,
            'tax_rate': 10,
          },
        ],
        'payments': [
          {'method': 0, 'amount': 500},
        ],
      },
    })!;
    final text = ReceiptLayout.lines(document).map((l) => l.text).toList();
    expect(text, contains('現金  ¥500'));
    expect(text, contains('日時: 2026-11-24 12:34:56'));
    expect(text.join(), isNot(contains('null')));
  });

  test('レポートの決済手段は、すべて日本語で印字する', () {
    final text = Slips.registerReport(
      storeName: '店',
      report: {
        'report_type': 'z',
        'breakdown': {
          'payment_breakdown': {
            for (final name in ReceiptLayout.paymentNames.keys) name: 100,
          },
        },
      },
    ).map((l) => l.text).join('\n');
    for (final label in ReceiptLayout.paymentNames.values) {
      expect(text, contains('$label  ¥100'));
    }
    expect(text, isNot(contains('house_account')));
  });

  test('保留票は、量り売り・オプションを含めて会計と同じ金額を載せる', () {
    final quote = const CartPricing().quote([
      ScannedItem(product: rice, quantity: 3),
    ]);
    final text = Slips.hold(
      storeName: '店',
      holdNumber: 5,
      operatorName: '山田',
      totalAmount: quote.total,
      details: quote.receiptDetails,
    ).map((l) => l.text).toList();
    expect(text, contains('3 x ¥150  = ¥450'));
    expect(text, contains('合計  ¥450'));
  });
}
