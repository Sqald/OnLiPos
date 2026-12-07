// 保留と呼び出し（読み取り・一覧の会計画面で共通）。
// 保留はサーバーに預け、同じ店舗のどの POS からでも呼び出せる。
import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:onlipos/receipt/receipt_printer.dart';
import 'package:onlipos/sale/hold_order_api.dart';
import 'package:onlipos/sale/hold_order_store.dart';
import 'package:onlipos/sale/sale_item.dart';
import 'package:onlipos/ui/app_theme.dart';
import 'package:onlipos/ui/common.dart';
import 'package:onlipos/ui/pad_field.dart';

/// カートを保留にして、保留票を印刷する。
/// サーバーに保存できないときはこの端末に預かり、ほかの端末で呼び出せないことを知らせる。
Future<void> saveHold(
  BuildContext context, {
  required String operatorName,
  required int operatorId,
  required List<ScannedItem> items,
  required int totalAmount,
  required List<Map<String, dynamic>> details,
}) async {
  var local = false;
  int holdNumber;
  try {
    holdNumber = await HoldOrderApi.createHold(
      operatorName: operatorName,
      operatorId: operatorId,
      totalAmount: totalAmount,
      items: items,
    );
  } catch (_) {
    local = true;
    holdNumber = HoldOrderStore().addHold(
      operatorName: operatorName,
      operatorId: operatorId,
      items: items,
      totalAmount: totalAmount,
    );
  }

  if (!context.mounted) return;
  final messenger = ScaffoldMessenger.of(context);
  unawaited(
    ReceiptPrinter.printHoldSlip(
      holdNumber: holdNumber,
      operatorName: operatorName,
      totalAmount: totalAmount,
      details: details,
    ).then((result) {
      if (result == PrintResult.failed && messenger.mounted) {
        showMessageOn(
          messenger,
          '保留番号 $holdNumber で保留しました。保留票は印字できませんでした',
          MessageType.warning,
        );
      }
    }),
  );
  showMessage(
    context,
    local
        ? '保留番号 $holdNumber：サーバーに送れないため、この端末だけで保留しました'
        : '保留番号 $holdNumber で保留しました',
    local ? MessageType.warning : MessageType.success,
  );
}

/// 保留を選んで取り出す。やめた・見つからないときは null
Future<List<ScannedItem>?> recallHold(BuildContext context) async {
  final choice = await showDialog<({int number, bool local})>(
    context: context,
    builder: (_) => const _HoldRecallDialog(),
  );
  if (choice == null) return null;

  List<ScannedItem>? items;
  var failed = false;
  if (!choice.local) {
    try {
      items = (await HoldOrderApi.recallHold(choice.number))?.items;
    } catch (_) {
      failed = true;
    }
  }
  items ??= HoldOrderStore().recallHoldWithInfo(choice.number)?.items;
  if (items == null && context.mounted) {
    showMessage(
      context,
      failed
          ? '保留番号 ${choice.number} を呼び出せませんでした。通信を確認してください'
          : '保留番号 ${choice.number} が見つかりません',
      MessageType.error,
    );
  }
  return items;
}

// ---- 保留呼び出しダイアログ -----------------------------------------

class _HoldRecallDialog extends StatefulWidget {
  const _HoldRecallDialog();

  @override
  State<_HoldRecallDialog> createState() => _HoldRecallDialogState();
}

class _HoldRecallDialogState extends State<_HoldRecallDialog> {
  final TextEditingController _controller = TextEditingController();
  List<HoldOrderEntry> _holds = [];
  bool _isLoading = true;
  bool _offline = false;

  @override
  void initState() {
    super.initState();
    _loadHolds();
  }

  Future<void> _loadHolds() async {
    List<HoldOrderEntry> holds = [];
    try {
      holds = await HoldOrderApi.getAllHolds();
    } catch (_) {
      _offline = true;
    }
    if (mounted) {
      setState(() {
        _holds = holds;
        _isLoading = false;
      });
    }
  }

  void _choose(int number, {bool local = false}) =>
      Navigator.of(context).pop((number: number, local: local));

  void _confirm() {
    final number = int.tryParse(_controller.text.trim());
    if (number != null) _choose(number);
  }

  Widget _card({
    required int number,
    required String operatorName,
    required int totalAmount,
    required DateTime createdAt,
    bool local = false,
  }) => Card(
    child: ListTile(
      leading: CircleAvatar(
        backgroundColor: Colors.purple[100],
        child: Text(
          '$number',
          style: TextStyle(
            fontWeight: FontWeight.bold,
            color: Colors.purple[900],
          ),
        ),
      ),
      title: Text('担当: $operatorName${local ? '（この端末のみ）' : ''}'),
      subtitle: Text(
        '${yen(totalAmount)}　${createdAt.toLocal().toString().substring(11, 16)}',
      ),
      onTap: () => _choose(number, local: local),
    ),
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final local = HoldOrderStore().allHolds;
    return AlertDialog(
      title: const Text('保留を呼び出す'),
      content: SizedBox(
        width: 420,
        child: _isLoading
            ? const SizedBox(
                height: 80,
                child: Center(child: CircularProgressIndicator()),
              )
            : SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (_offline)
                      const Text(
                        'サーバーにつながらないため、ほかの端末の保留は表示できません',
                        style: TextStyle(color: AppColors.danger),
                      ),
                    if (_holds.isNotEmpty || local.isNotEmpty) ...[
                      const Text(
                        '保留中の注文',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          color: Colors.grey,
                        ),
                      ),
                      const SizedBox(height: 8),
                      for (final h in _holds)
                        _card(
                          number: h.holdNumber,
                          operatorName: h.operatorName,
                          totalAmount: h.totalAmount,
                          createdAt: h.createdAt,
                        ),
                      for (final h in local)
                        _card(
                          number: h.holdNumber,
                          operatorName: h.operatorName,
                          totalAmount: h.totalAmount,
                          createdAt: h.createdAt,
                          local: true,
                        ),
                      const Divider(height: 24),
                    ],
                    PadField(
                      controller: _controller,
                      title: '保留番号',
                      autofocus: _holds.isEmpty && local.isEmpty,
                      decoration: const InputDecoration(labelText: '保留番号'),
                      style: const TextStyle(fontSize: 24),
                      onSubmitted: (_) => _confirm(),
                    ),
                  ],
                ),
              ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('やめる'),
        ),
        ElevatedButton(onPressed: _confirm, child: const Text('呼び出す')),
      ],
    );
  }
}
