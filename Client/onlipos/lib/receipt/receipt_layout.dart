/// レシートの記録を、印字する行に並べる。印字・再印字・ジャーナル画面で共通に使う。
/// サーバーの ReceiptLayout と同じ結果になること（receipt_layouts.json で両方を確認する）。
library;

import 'package:onlipos/receipt/receipt_document.dart';
import 'package:onlipos/ui/common.dart';

/// 印字する1行。align: 0 左 / 1 中央 / 2 右、size: 0 標準 / 1 縦倍 / 2 横倍 / 3 縦横倍。
/// qr があれば QRコード
class ReceiptLine {
  const ReceiptLine(
    this.text, {
    this.align = 0,
    this.bold = false,
    this.size = 0,
    this.qr,
  });

  const ReceiptLine.qr(String data) : this('', align: 1, qr: data);

  static const blank = ReceiptLine('');
  static final rule = ReceiptLine('-' * 32, align: 1);

  final String text;
  final int align;
  final bool bold;
  final int size;
  final String? qr;

  Map<String, dynamic> toJson() => {
    'text': text,
    'align': align,
    'bold': bold,
    'size': size,
    'qr': qr,
  };
}

class ReceiptLayout {
  static const paymentLabels = {
    0: '現金',
    1: 'カード',
    2: 'バーコード決済',
    3: '電子マネー',
    4: 'ポイント',
    5: '商品券',
    6: '掛売',
  };

  static const paymentNames = {
    'cash': '現金',
    'card': 'カード',
    'barcode': 'バーコード決済',
    'emoney': '電子マネー',
    'points': 'ポイント',
    'voucher': '商品券',
    'house_account': '掛売',
  };

  static String paymentLabel(Object? code) => paymentLabels[code] ?? 'その他';

  static List<ReceiptLine> lines(ReceiptDocument d, {bool reprint = false}) =>
      switch (d['kind']) {
        'sale' => _sale(d, reprint),
        'refund' => _refund(d, reprint),
        _ => const [],
      };

  static List<ReceiptLine> _sale(ReceiptDocument d, bool reprint) {
    final footer = (d['footer']?.toString() ?? '')
        .split('\n')
        .map((l) => l.trim())
        .where((l) => l.isNotEmpty);
    return [
      ..._header(d, '領 収 書', reprint),
      if (_filled(d['invoice_number']))
        ReceiptLine('登録番号: ${d['invoice_number']}'),
      if (_filled(d['note'])) ReceiptLine('${d['note']}', bold: true),
      ReceiptLine.rule,
      ReceiptLine.blank,
      for (final l in _list(d['lines'])) ..._item(l),
      ReceiptLine.blank,
      ReceiptLine.rule,
      for (final x in _list(d['discounts']))
        ReceiptLine('${x['name']}  -${_yen(x['amount'])}', align: 2),
      ReceiptLine('税抜小計  ${_yen(d['subtotal_ex_tax'])}', align: 2),
      ReceiptLine('消費税  ${_yen(d['tax_amount'])}', align: 2),
      ReceiptLine(
        '合計  ${_yen(d['total_amount'])}',
        align: 2,
        size: 3,
        bold: true,
      ),
      ..._taxLines(d),
      ReceiptLine.blank,
      for (final p in _list(d['payments']))
        ReceiptLine(
          '${paymentLabel(p['method'])}  ${_yen(p['amount'])}',
          align: 2,
        ),
      if (d['tendered'] != null) ...[
        ReceiptLine('お預かり  ${_yen(d['tendered'])}', align: 2),
        ReceiptLine('お釣り  ${_yen(d['change'])}', align: 2, size: 1, bold: true),
      ],
      ReceiptLine.blank,
      ReceiptLine.rule,
      if (_list(d['lines']).any(_reduced))
        const ReceiptLine('※は軽減税率の対象です', align: 1),
      for (final line in footer) ReceiptLine(line, align: 1),
      if (d['points_balance'] != null)
        ReceiptLine(
          '今回ポイント ${d['points_earned']} / 残高 ${d['points_balance']}',
          align: 1,
        ),
      if (d['issued_coupon'] is Map) ..._coupon(d['issued_coupon'] as Map),
      const ReceiptLine('ご利用ありがとうございます', align: 1),
      if (_filled(d['receipt_url'])) ...[
        const ReceiptLine('電子レシート', align: 1),
        ReceiptLine.qr('${d['receipt_url']}'),
        ReceiptLine.blank,
        const ReceiptLine('返品用', align: 1),
      ],
      ReceiptLine.qr('${d['receipt_number']}'),
      ReceiptLine('${d['receipt_number']}', align: 1),
    ];
  }

  // 自動発行したクーポン。コードは QR でも読める
  static List<ReceiptLine> _coupon(Map c) => [
    ReceiptLine.rule,
    const ReceiptLine('次回使えるクーポン', align: 1, bold: true),
    ReceiptLine('${c['name']}', align: 1),
    ReceiptLine('${c['benefit']}', align: 1, size: 3, bold: true),
    if (_filled(c['condition'])) ReceiptLine('${c['condition']}', align: 1),
    ReceiptLine('有効期限 ${c['ends_on']} まで', align: 1),
    ReceiptLine.qr('${c['code']}'),
    ReceiptLine('${c['code']}', align: 1),
    ReceiptLine.rule,
  ];

  static List<ReceiptLine> _refund(ReceiptDocument d, bool reprint) {
    final original = _time(d['original_issued_at']);
    return [
      ..._header(d, '返品レシート', reprint),
      if (_filled(d['invoice_number']))
        ReceiptLine('登録番号: ${d['invoice_number']}'),
      ReceiptLine('元のレシート: ${d['original_receipt_number']}'),
      ReceiptLine(
        '元の取引日: ${original.length < 10 ? original : original.substring(0, 10)}',
      ),
      ReceiptLine.rule,
      ReceiptLine.blank,
      for (final l in _list(d['lines'])) ..._item(l),
      ReceiptLine.blank,
      ReceiptLine.rule,
      ReceiptLine(
        '返金合計  ${_yen(d['total_amount'])}',
        align: 2,
        size: 3,
        bold: true,
      ),
      ..._taxLines(d),
      ReceiptLine.blank,
      for (final p in _list(d['payments']))
        ReceiptLine(
          '返金 ${paymentLabel(p['method'])}  ${_yen(p['amount'])}',
          align: 2,
        ),
      ReceiptLine.blank,
      ReceiptLine.rule,
      if (_list(d['lines']).any(_reduced))
        const ReceiptLine('※は軽減税率の対象です', align: 1),
      const ReceiptLine('ご利用ありがとうございます', align: 1),
      ReceiptLine.qr('${d['receipt_number']}'),
      ReceiptLine('${d['receipt_number']}', align: 1),
    ];
  }

  static List<ReceiptLine> _header(
    ReceiptDocument d,
    String title,
    bool reprint,
  ) => [
    ReceiptLine('${d['store_name']}', align: 1, size: 3, bold: true),
    ReceiptLine.blank,
    ReceiptLine(title, align: 1, size: 1),
    if (reprint) const ReceiptLine('（再印字）', align: 1, bold: true),
    ReceiptLine.rule,
    ReceiptLine('日時: ${_time(d['issued_at'])}'),
    ReceiptLine('No: ${d['receipt_number']}'),
  ];

  static List<ReceiptLine> _item(Map<String, dynamic> l) {
    final title = [
      if (_filled(l['code'])) '${l['code']}',
      '${l['name']}',
    ].join('  ');
    final original = l['original_unit_price'];
    final String price;
    if (l['weight_grams'] != null) {
      price = '${l['weight_grams']}g (100gあたり${_yen(l['unit_price'])})';
    } else if (original != null) {
      price = '${l['quantity']} x ${_yen(original)} → ${_yen(l['unit_price'])}';
    } else {
      price = '${l['quantity']} x ${_yen(l['unit_price'])}';
    }
    return [
      ReceiptLine(_reduced(l) ? '$title ※' : title, bold: true),
      ReceiptLine('$price  = ${_yen(l['subtotal'])}', align: 2),
      if (original != null)
        ReceiptLine(
          _filled(l['discount_reason'])
              ? '[値引: ${l['discount_reason']}]'
              : '[値引]',
          align: 2,
        ),
    ];
  }

  static List<ReceiptLine> _taxLines(ReceiptDocument d) {
    final rows = _list(d['tax_breakdown']);
    if (rows.isEmpty) return const [];
    return [
      ReceiptLine.blank,
      for (final b in rows)
        ReceiptLine(
          b['tax_type'] == 2
              ? '非課税対象  ${_yen(b['taxable_amount'])}'
              : '${b['tax_rate']}%対象  ${_yen(b['taxable_amount'])} '
                    '(${b['tax_type'] == 1 ? '外税' : '内税'} ${_yen(b['tax_amount'])})',
          align: 2,
        ),
    ];
  }

  static List<Map<String, dynamic>> _list(Object? value) =>
      (value as List<dynamic>? ?? const []).cast<Map<String, dynamic>>();

  static bool _filled(Object? value) => value != null && '$value'.isNotEmpty;

  static bool _reduced(Map<String, dynamic> l) {
    final rate = (l['tax_rate'] as num?)?.toInt() ?? 0;
    return rate >= 1 && rate <= 9;
  }

  static String _yen(Object? amount) => yen(amount as num? ?? 0);

  // 日本時間で表示する（端末の時差の設定に左右されない）
  static String _time(Object? iso) {
    final time = DateTime.tryParse(iso?.toString() ?? '');
    if (time == null) return '';
    final jst = time.toUtc().add(const Duration(hours: 9));
    return jst.toIso8601String().split('.').first.replaceFirst('T', ' ');
  }
}
