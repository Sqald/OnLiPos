import 'package:material_ui/material_ui.dart';
import 'package:onlipos/ui/common.dart';
import 'package:onlipos/ui/key_field.dart';
import 'package:onlipos/ui/num_pad.dart';
import 'package:onlipos/product/product.dart';
import 'package:onlipos/ui/text_entry.dart';

/// 価格変更ダイアログ。定価/店舗売価のボタンと手動値引き入力欄を提供する。
/// 戻り値: (price: 選択価格, reason: 値引き理由 or null)
class PriceEditDialog extends StatefulWidget {
  final Product product;

  /// いまの値段（店内飲食では店内の価格）
  final int basePrice;

  const PriceEditDialog({
    super.key,
    required this.product,
    required this.basePrice,
  });

  @override
  State<PriceEditDialog> createState() => _PriceEditDialogState();
}

class _PriceEditDialogState extends State<PriceEditDialog> {
  final TextEditingController _priceController = TextEditingController();
  final TextEditingController _reasonController = TextEditingController();
  bool _isManual = false;

  Product get _product => widget.product;

  @override
  void initState() {
    super.initState();
    _priceController.text = '${widget.basePrice}';
    KeyInput.selectAll(_priceController);
  }

  @override
  void dispose() {
    _priceController.dispose();
    _reasonController.dispose();
    super.dispose();
  }

  // 定価/店舗売価ボタンから選択（値引き理由なし）
  void _select(int price) {
    Navigator.of(context).pop((price: price, reason: null as String?));
  }

  // 手動入力した価格・理由を確定して呼び出し元に返す
  void _applyManual() {
    final p = int.tryParse(_priceController.text);
    if (p == null || p < 0) return;
    final reason = _reasonController.text.trim().isEmpty
        ? null
        : _reasonController.text.trim();
    Navigator.of(context).pop((price: p, reason: reason));
  }

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 700;
    final choices = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          _product.name,
          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
        ),
        const SizedBox(height: 12),
        if (_product.hasStorePrice) ...[
          OutlinedButton(
            onPressed: () => _select(_product.listPrice),
            child: Text('基本価格 ${yen(_product.listPrice)} にする'),
          ),
          const SizedBox(height: 6),
        ],
        OutlinedButton(
          onPressed: () => _select(widget.basePrice),
          child: Text(
            _product.hasStorePrice
                ? 'この店舗の価格 ${yen(widget.basePrice)} にする'
                : '元の値段 ${yen(widget.basePrice)} にする',
          ),
        ),
        const Divider(height: 24),
        CheckboxListTile(
          value: _isManual,
          onChanged: (v) => setState(() => _isManual = v ?? false),
          title: const Text('金額を入力して変える'),
          subtitle: const Text('会計のときに、値引きできる人の確認が必要です'),
          controlAffinity: ListTileControlAffinity.leading,
          contentPadding: EdgeInsets.zero,
        ),
        if (_isManual) ...[
          KeyField(
            controller: _priceController,
            autofocus: true,
            number: true,
            maxLength: 8,
            textAlign: TextAlign.right,
            style: const TextStyle(fontSize: 26, fontWeight: FontWeight.bold),
            decoration: const InputDecoration(
              labelText: '新しい値段',
              prefixText: '¥ ',
            ),
            onSubmitted: (_) => _applyManual(),
          ),
          const SizedBox(height: 10),
          TextEntry(
            controller: _reasonController,
            decoration: const InputDecoration(labelText: '理由（例: 賞味期限値引き）'),
          ),
        ],
      ],
    );
    final pad = NumPad(
      controller: _priceController,
      showDoubleZero: true,
      maxLength: 8,
      keyHeight: 50,
    );
    return AlertDialog(
      title: const Text('値段を変える'),
      content: SizedBox(
        width: _isManual && wide ? 620 : 360,
        child: SingleChildScrollView(
          child: !_isManual
              ? choices
              : wide
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Expanded(child: choices),
                    const SizedBox(width: 18),
                    SizedBox(width: 240, child: pad),
                  ],
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [choices, const SizedBox(height: 10), pad],
                ),
        ),
      ),
      actions: [
        OutlinedButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('やめる'),
        ),
        if (_isManual)
          ElevatedButton(onPressed: _applyManual, child: const Text('この値段にする')),
      ],
    );
  }
}
