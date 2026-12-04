/// レシートの記録（サーバーの ReceiptDocument と同じ形式）。
///
/// 通信できるときは、サーバーが会計の確定時に作った記録をそのまま印字する。
/// 通信できないときは [localSale] で同じ形式を作って印字し、その内容を会計と一緒に送る。
library;

import 'package:onlipos/sale/cart_pricing.dart';

typedef ReceiptDocument = Map<String, dynamic>;

class ReceiptDocuments {
  static const version = 1;

  static ReceiptDocument localSale({
    required String storeName,
    required String receiptNumber,
    required DateTime issuedAt,
    required String invoiceNumber,
    required CartQuote quote,
    required List<({String name, int amount})> discounts,
    required List<({int method, int amount})> payments,
    int? tendered,
    String note = '',
    String footer = '',
  }) {
    final cash = payments
        .where((p) => p.method == 0)
        .fold(0, (sum, p) => sum + p.amount);
    final paid = cash > 0 && tendered != null && tendered >= cash
        ? tendered
        : null;
    return {
      'version': version,
      'kind': 'sale',
      'store_name': storeName,
      'receipt_number': receiptNumber,
      'issued_at': isoWithOffset(issuedAt),
      'invoice_number': invoiceNumber,
      'note': note,
      'lines': [for (final d in quote.receiptDetails) _line(d)],
      'discounts': [
        for (final d in discounts) {'name': d.name, 'amount': d.amount},
      ],
      'subtotal_ex_tax': quote.total - quote.tax,
      'tax_amount': quote.tax,
      'total_amount': quote.total,
      'tax_breakdown': [
        for (final b in quote.taxBreakdown)
          {
            'tax_rate': b['tax_rate'],
            'tax_type': b['tax_type'],
            'taxable_amount': b['taxable_amount'],
            'tax_amount': b['tax_amount'],
          },
      ],
      'payments': [
        for (final p in payments) {'method': p.method, 'amount': p.amount},
      ],
      'tendered': paid,
      'change': paid == null ? null : paid - cash,
      'footer': footer,
      'points_earned': null,
      'points_balance': null,
      'receipt_url': null,
      'issued_coupon': null,
    };
  }

  static Map<String, dynamic> _line(Map<String, dynamic> d) {
    final original = d['original_unit_price'] as int?;
    return {
      'code': (d['product_code'] ?? d['bundle_code'] ?? '').toString(),
      'name': d['product_name'],
      'quantity': d['quantity'],
      'unit_price': d['unit_price'],
      'subtotal': d['subtotal'],
      'tax_rate': d['tax_rate'],
      'weight_grams': d['weight_grams'],
      'original_unit_price': original,
      'discount_reason': original == null ? null : d['discount_reason'],
    };
  }

  /// 時差つきの日時（端末の時刻のまま、サーバーと取り違えないようにする）
  static String isoWithOffset(DateTime time) {
    final local = time.toLocal();
    final offset = local.timeZoneOffset;
    String two(int n) => n.abs().toString().padLeft(2, '0');
    final sign = offset.isNegative ? '-' : '+';
    return '${local.toIso8601String().split('.').first}'
        '$sign${two(offset.inHours)}:${two(offset.inMinutes.remainder(60))}';
  }

  /// 記録を返さない以前のサーバーで返品したときの、返品レシート
  static ReceiptDocument localRefund({
    required String storeName,
    required String receiptNumber,
    required String invoiceNumber,
    required Map<String, dynamic> sale,
    required List<Map<String, dynamic>> lines,
    required int totalAmount,
    required List<({int method, int amount})> payments,
  }) => {
    'version': version,
    'kind': 'refund',
    'store_name': storeName,
    'receipt_number': receiptNumber,
    'issued_at': isoWithOffset(DateTime.now()),
    'invoice_number': invoiceNumber,
    'original_receipt_number': sale['receipt_number']?.toString() ?? '',
    'original_issued_at': sale['created_at']?.toString() ?? '',
    'lines': lines,
    'total_amount': totalAmount,
    'tax_breakdown': <Map<String, dynamic>>[],
    'payments': [
      for (final p in payments) {'method': p.method, 'amount': p.amount},
    ],
  };

  /// 記録を返さない以前のサーバーの、ジャーナルの内容から組み立てる
  static ReceiptDocument? fromLegacyEntry(Map<String, dynamic> entry) {
    final payload = entry['payload'] as Map<String, dynamic>? ?? {};
    final type = entry['entry_type'];
    if (type != 'sale' && type != 'refund') return null;
    int number(Object? value) => (value as num?)?.toInt() ?? 0;
    final lines = [
      for (final d in (payload['details'] as List<dynamic>? ?? []))
        {
          'code': '',
          'name': (d as Map)['product_name']?.toString() ?? '',
          'quantity': number(d['quantity']),
          'unit_price': number(d['unit_price']),
          'subtotal': number(d['subtotal']),
          'tax_rate': number(d['tax_rate']),
          'weight_grams': null,
          'original_unit_price':
              number(d['original_unit_price']) > number(d['unit_price'])
              ? number(d['original_unit_price'])
              : null,
          'discount_reason': d['discount_reason'],
        },
    ];
    final common = {
      'version': version,
      'kind': type,
      'store_name': payload['store_name']?.toString() ?? '',
      'receipt_number': entry['receipt_number']?.toString() ?? '',
      'issued_at': entry['printed_at']?.toString() ?? '',
      'invoice_number': '',
      'lines': lines,
      'total_amount': number(payload['total_amount']),
      'tax_breakdown': <Map<String, dynamic>>[],
      'payments': [
        for (final p in (payload['payments'] as List<dynamic>? ?? []))
          {
            'method': number((p as Map)['method']),
            'amount': number(p['amount']),
          },
      ],
      'reconstructed': true,
    };
    if (type == 'refund') {
      return {
        ...common,
        'original_receipt_number':
            payload['original_receipt_number']?.toString() ?? '',
        'original_issued_at': '',
      };
    }
    return {
      ...common,
      'note': '',
      'discounts': <Map<String, dynamic>>[],
      'subtotal_ex_tax': number(payload['subtotal_ex_tax']),
      'tax_amount': number(payload['tax_amount']),
      'tendered': null,
      'change': null,
      'footer': '',
      'points_earned': null,
      'points_balance': null,
      'receipt_url': null,
      'issued_coupon': null,
    };
  }
}
