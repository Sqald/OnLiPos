/// レシート以外の伝票（保留票・途中回収・領収書・点検/精算レポート）を、印字する行に並べる。
library;

import 'package:onlipos/receipt/receipt_layout.dart';
import 'package:onlipos/ui/common.dart';

class Slips {
  static String _now(DateTime? at) =>
      (at ?? DateTime.now()).toString().substring(0, 19);

  static String _yen(Object? amount) => yen(amount as num? ?? 0);

  static List<ReceiptLine> hold({
    required String storeName,
    required int holdNumber,
    required String operatorName,
    required int totalAmount,
    required List<Map<String, dynamic>> details,
    DateTime? at,
  }) => [
    ReceiptLine(storeName, align: 1, size: 2, bold: true),
    ReceiptLine.blank,
    const ReceiptLine('** 保  留  票 **', align: 1, size: 1, bold: true),
    ReceiptLine.rule,
    ReceiptLine('日時: ${_now(at)}'),
    ReceiptLine('担当: $operatorName'),
    ReceiptLine.rule,
    const ReceiptLine('保 留 番 号', align: 1, bold: true),
    ReceiptLine('$holdNumber', align: 1, size: 3, bold: true),
    ReceiptLine.rule,
    ReceiptLine.blank,
    for (final d in details) ...[
      ReceiptLine('${d['product_name']}', bold: true),
      ReceiptLine(
        d['weight_grams'] != null
            ? '${d['weight_grams']}g  = ${_yen(d['subtotal'])}'
            : '${d['quantity']} x ${_yen(d['unit_price'])}  = ${_yen(d['subtotal'])}',
        align: 2,
      ),
    ],
    ReceiptLine.blank,
    ReceiptLine.rule,
    ReceiptLine('合計  ${yen(totalAmount)}', align: 2, size: 1, bold: true),
    ReceiptLine.blank,
    const ReceiptLine('この票を係員にお渡しください', align: 1),
  ];

  static List<ReceiptLine> pickup({
    required String storeName,
    required int amount,
    required String employeeName,
    String? reason,
    DateTime? at,
  }) => [
    ReceiptLine(storeName, align: 1, size: 3, bold: true),
    ReceiptLine.blank,
    const ReceiptLine('** レジ金 途中回収 **', align: 1, size: 1),
    ReceiptLine.rule,
    ReceiptLine('日時: ${_now(at)}'),
    ReceiptLine('担当: $employeeName'),
    ReceiptLine.rule,
    const ReceiptLine('回収金額', align: 1),
    ReceiptLine(yen(amount), align: 1, size: 3, bold: true),
    ReceiptLine.rule,
    if (reason != null && reason.isNotEmpty) ReceiptLine('理由: $reason'),
    ReceiptLine.blank,
  ];

  /// 領収書（宛名・但し書き付き）。receipt は issue_receipt の応答の receipt 部
  static List<ReceiptLine> formalReceipt({
    required String storeName,
    required Map<String, dynamic> receipt,
    required bool reissue,
    DateTime? at,
  }) {
    final addressee = receipt['addressee']?.toString() ?? '';
    final invoiceNumber =
        receipt['invoice_registration_number']?.toString() ?? '';
    final breakdowns = (receipt['tax_breakdowns'] as List<dynamic>? ?? [])
        .cast<Map<String, dynamic>>();
    final issued =
        at ??
        DateTime.tryParse(receipt['issued_at']?.toString() ?? '')?.toLocal() ??
        DateTime.now();
    return [
      const ReceiptLine('領 収 書', align: 1, size: 3, bold: true),
      if (reissue) const ReceiptLine('（再発行）', align: 1, bold: true),
      ReceiptLine.blank,
      ReceiptLine(
        '発行日: ${issued.year}年${issued.month}月${issued.day}日',
        align: 2,
      ),
      ReceiptLine.rule,
      ReceiptLine.blank,
      // 宛名（空欄のときは、手書き用の線を印字する）
      ReceiptLine(
        addressee.isEmpty ? '＿＿＿＿＿＿＿＿＿＿＿  様' : '$addressee  様',
        size: 1,
        bold: addressee.isNotEmpty,
      ),
      ReceiptLine.blank,
      const ReceiptLine('金額', align: 1),
      ReceiptLine(
        '${_yen(receipt['total_amount'])}-',
        align: 1,
        size: 3,
        bold: true,
      ),
      ReceiptLine.blank,
      ReceiptLine('但し ${receipt['purpose'] ?? 'お品代として'}'),
      const ReceiptLine('上記正に領収いたしました', align: 1),
      ReceiptLine.blank,
      if (breakdowns.isNotEmpty) ...[
        ReceiptLine.rule,
        const ReceiptLine('[内訳]'),
        for (final b in breakdowns)
          ReceiptLine(
            const {2, 'tax_free'}.contains(b['tax_type'])
                ? '非課税対象  ${_yen(b['taxable_amount'])}'
                : '${b['tax_rate'] ?? 0}%対象  ${_yen(b['taxable_amount'])} (消費税 ${_yen(b['tax_amount'])})',
            align: 2,
          ),
      ],
      ReceiptLine.rule,
      if (invoiceNumber.isNotEmpty) ReceiptLine('登録番号: $invoiceNumber'),
      ReceiptLine('取引No: ${receipt['receipt_number'] ?? ''}'),
      ReceiptLine.blank,
      ReceiptLine(storeName, bold: true),
      ReceiptLine.blank,
      // 収入印紙欄（5万円以上の営業に関する受取書）
      if (receipt['revenue_stamp_required'] == true) ...const [
        ReceiptLine('┌────────┐', align: 2),
        ReceiptLine('│　収入印紙　　　│', align: 2),
        ReceiptLine('│　　　　　　　　│', align: 2),
        ReceiptLine('└────────┘', align: 2),
      ],
    ];
  }

  /// 点検（X）/ 精算（Z）レポート。report は register_report の応答
  static List<ReceiptLine> registerReport({
    required String storeName,
    required Map<String, dynamic> report,
    DateTime? at,
  }) {
    final isZ = report['report_type'] == 'z';
    final session = (report['register_session'] as Map?) ?? {};
    final totals = (report['totals'] as Map?) ?? {};
    final breakdown = (report['breakdown'] as Map?) ?? {};
    final payments = (breakdown['payment_breakdown'] as Map?) ?? {};
    final taxRows = (breakdown['tax_breakdown'] as List<dynamic>?) ?? [];
    ReceiptLine row(String text, {bool bold = false, int size = 0}) =>
        ReceiptLine(text, align: 2, bold: bold, size: size);
    return [
      ReceiptLine(storeName, align: 1, size: 3, bold: true),
      ReceiptLine.blank,
      ReceiptLine(
        isZ ? '** 精算レポート (Z) **' : '** 点検レポート (X) **',
        align: 1,
        size: 1,
        bold: true,
      ),
      ReceiptLine.rule,
      ReceiptLine('発行日時: ${_now(at).substring(0, 16)}'),
      ReceiptLine('営業日: ${session['business_date'] ?? ''}'),
      ReceiptLine('レジNo: ${session['pos_name'] ?? ''}'),
      ReceiptLine('精算No(Z): ${session['z_number'] ?? ''}'),
      ReceiptLine.rule,
      row('売上件数  ${totals['sales_count'] ?? 0} 件'),
      row('総売上  ${_yen(totals['sales_total'])}', bold: true),
      row('値引合計  ${_yen(totals['discount_total'])}'),
      row(
        '返品  ${totals['refund_count'] ?? 0}件 ${_yen(totals['refund_total'])}',
      ),
      row('取消  ${totals['void_count'] ?? 0}件 ${_yen(totals['void_total'])}'),
      if (payments.isNotEmpty) ...[
        ReceiptLine.rule,
        const ReceiptLine('[決済手段別]'),
        for (final e in payments.entries)
          row(
            '${ReceiptLayout.paymentNames[e.key] ?? e.key}  ${_yen(e.value)}',
          ),
      ],
      if (taxRows.isNotEmpty) ...[
        ReceiptLine.rule,
        const ReceiptLine('[税率別]'),
        for (final r in taxRows.cast<Map<dynamic, dynamic>>())
          row(
            '${r['tax_rate']}%対象  ${_yen(r['net_amount'])} (税 ${_yen(r['net_tax'])})',
          ),
      ],
      ReceiptLine.rule,
      const ReceiptLine('[現金]'),
      row('釣銭準備金  ${_yen(session['opening_float'])}'),
      row('現金売上  ${_yen(totals['cash_sales_total'])}'),
      row('現金返金  ${_yen(totals['cash_refund_total'])}'),
      row('入金  ${_yen(totals['cash_in_total'])}'),
      row('出金  ${_yen(totals['cash_out_total'])}'),
      row('理論在高  ${_yen(report['expected_cash_amount'])}', bold: true),
      if (isZ) ...[
        row('実査額  ${_yen(report['closing_counted_amount'])}', bold: true),
        row('過不足  ${_yen(report['cash_diff_amount'])}', bold: true, size: 1),
        if (report['next_opening_float'] != null)
          row('翌営業日準備金  ${_yen(report['next_opening_float'])}'),
      ],
      ReceiptLine.rule,
      ReceiptLine.blank,
    ];
  }
}
