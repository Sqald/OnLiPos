/// 返品の最後の確認。支払方法が2つ以上考えられるとき（併用払い・現金以外）は、
/// どの方法でいくら返すかを指定できる。
library;

import 'package:material_ui/material_ui.dart';
import 'package:onlipos/receipt/receipt_layout.dart';
import 'package:onlipos/ui/app_theme.dart';
import 'package:onlipos/ui/common.dart';
import 'package:onlipos/ui/key_field.dart';

/// サーバーの見積もり（/api/v1/refunds/quote）
class RefundQuote {
  RefundQuote.fromJson(Map<String, dynamic> json)
    : amount = (json['refund_amount'] as num).toInt(),
      newTotal = (json['new_total_amount'] as num?)?.toInt(),
      initial = _byMethod(json['payments']),
      refundable = _byMethod(json['refundable']);

  final int amount;

  /// 打ち直すときの新しい会計の金額
  final int? newTotal;
  final Map<int, int> initial;
  final Map<int, int> refundable;

  static Map<int, int> _byMethod(Object? rows) => {
    for (final p in (rows as List<dynamic>? ?? const []).cast<Map>())
      (p['method'] as num).toInt(): (p['amount'] as num).toInt(),
  };

  /// 返金に選べる方法（現金と、元の会計で払って残っている方法）
  List<int> get methods => [
    0,
    for (final e in refundable.entries)
      if (e.key != 0 && e.value > 0) e.key,
  ];
}

/// 返金する内訳を返す。やめたときは null
Future<List<({int method, int amount})>?> showRefundConfirmDialog(
  BuildContext context,
  RefundQuote quote,
) => showDialog<List<({int method, int amount})>>(
  context: context,
  builder: (_) => _RefundConfirmDialog(quote),
);

class _RefundConfirmDialog extends StatefulWidget {
  const _RefundConfirmDialog(this.quote);

  final RefundQuote quote;

  @override
  State<_RefundConfirmDialog> createState() => _RefundConfirmDialogState();
}

class _RefundConfirmDialogState extends State<_RefundConfirmDialog> {
  late final Map<int, TextEditingController> _amounts = {
    for (final method in widget.quote.methods)
      method: TextEditingController(
        text: '${widget.quote.initial[method] ?? 0}',
      ),
  };

  @override
  void dispose() {
    for (final c in _amounts.values) {
      c.dispose();
    }
    super.dispose();
  }

  int _value(int method) => int.tryParse(_amounts[method]!.text) ?? 0;

  int get _rest =>
      widget.quote.amount -
      _amounts.keys.fold(0, (sum, method) => sum + _value(method));

  // 現金以外は、元の会計で払った残りまで
  bool _over(int method) =>
      method != 0 && _value(method) > (widget.quote.refundable[method] ?? 0);

  bool get _valid => _rest == 0 && !_amounts.keys.any(_over);

  @override
  Widget build(BuildContext context) {
    final quote = widget.quote;
    return AlertDialog(
      title: Text('${yen(quote.amount)} を返金しますか？'),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                quote.newTotal == null
                    ? '返品を登録し、返品レシートを印刷します。'
                    : '元の会計を全額返金し、残りの商品を ${yen(quote.newTotal)} で会計し直します。'
                          '返品レシートと新しいレシートを印刷します。',
              ),
              if (_amounts.length > 1) ...[
                const SizedBox(height: 12),
                for (final method in _amounts.keys)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: KeyField(
                      controller: _amounts[method]!,
                      number: true,
                      maxLength: 9,
                      textAlign: TextAlign.right,
                      decoration: InputDecoration(
                        labelText: '${ReceiptLayout.paymentLabel(method)}で返す金額',
                        helperText: method == 0
                            ? null
                            : '${yen(quote.refundable[method])} まで',
                        errorText: _over(method) ? '支払った額を超えています' : null,
                      ),
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                if (_rest != 0)
                  Text(
                    _rest > 0 ? 'あと ${yen(_rest)}' : '${yen(-_rest)} 多いです',
                    style: const TextStyle(color: AppColors.danger),
                  ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('やめる'),
        ),
        ElevatedButton(
          style: ElevatedButton.styleFrom(backgroundColor: AppColors.danger),
          onPressed: _valid
              ? () => Navigator.pop(context, [
                  for (final method in _amounts.keys)
                    if (_value(method) > 0)
                      (method: method, amount: _value(method)),
                ])
              : null,
          child: const Text('返金する'),
        ),
      ],
    );
  }
}
