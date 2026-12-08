/// 返品・返金処理画面。不正防止のため従業員2名の認証を必須とし、
/// レシート番号(手入力またはQR読み取り)で対象の会計を検索、
/// 商品ごとに返品数量を指定してサーバーへ登録・返品レシートを印字する。
library;

import 'package:onlipos/storage/secure_store.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onlipos/ui/common.dart';
import 'package:onlipos/ui/key_field.dart';
import 'package:onlipos/ui/app_theme.dart';
import 'package:onlipos/ui/app_header.dart';
import 'package:onlipos/sale/cart_panel.dart';
import 'package:onlipos/login/employee_auth_dialog.dart';
import 'package:onlipos/api/pos_api_client.dart';
import 'package:onlipos/refund/refund_api.dart';
import 'package:onlipos/refund/refund_confirm_dialog.dart';
import 'package:onlipos/refund/qr_scan_receipt_view.dart';
import 'package:onlipos/receipt/receipt_document.dart';
import 'package:onlipos/receipt/receipt_layout.dart';
import 'package:onlipos/receipt/receipt_printer.dart';

class ReturnRefundView extends StatefulWidget {
  final String operatorName;
  final int operatorId;

  const ReturnRefundView({
    super.key,
    this.operatorName = '担当者',
    this.operatorId = 0,
  });

  @override
  State<ReturnRefundView> createState() => _ReturnRefundViewState();
}

class _ReturnRefundViewState extends State<ReturnRefundView> {
  // 従業員認証（2名）
  final List<int?> _employeeIds = [null, null];
  final List<String?> _employeeNames = [null, null];

  final TextEditingController _receiptNumberController =
      TextEditingController();
  bool _saleLoading = false;
  Map<String, dynamic>? _saleData;

  // 返品する数量（saledetail id -> quantity to return）
  final Map<int, int> _returnQuantities = {};
  bool _submitLoading = false;

  // 全額返金して、返品しない商品を会計し直す
  bool _reissue = false;

  @override
  void dispose() {
    _receiptNumberController.dispose();
    super.dispose();
  }

  bool get _twoAuthenticated =>
      _employeeIds[0] != null && _employeeIds[1] != null;

  // 返品できる担当者を1人確認する（権限はサーバーで確認。同じ人は2回使えない）
  Future<void> _authenticate(int index) async {
    final operator = await showEmployeeAuthDialog(
      context,
      title: '返品の確認（${index + 1}人目）',
      permission: 'refund',
    );
    if (operator == null || !mounted) return;
    if (_employeeIds[1 - index] == operator.id) {
      showMessage(context, '2人目は、別の人が確認してください', MessageType.error);
      return;
    }
    setState(() {
      _employeeIds[index] = operator.id;
      _employeeNames[index] = operator.name;
    });
  }

  // QRスキャン画面を開き、読み取ったレシート番号を入力欄に反映する
  Future<void> _openQrScanner() async {
    final value = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => const QrScanReceiptView()),
    );
    if (value != null && mounted) {
      _receiptNumberController.text = value;
    }
  }

  // レシート番号で対象の売上を検索する。返品済みの場合は処理を中断する
  Future<void> _loadSale() async {
    final receipt = _receiptNumberController.text.trim();
    if (receipt.isEmpty) {
      showMessage(context, 'レシート番号を入力するかQRで読み取ってください', MessageType.error);
      return;
    }
    setState(() {
      _saleLoading = true;
      _saleData = null;
      _returnQuantities.clear();
      _reissue = false;
    });
    final result = await RefundApi.getSaleByReceipt(receipt);
    if (!mounted) return;
    setState(() => _saleLoading = false);
    if (result['success'] == true && result['details'] != null) {
      final sale = result['sale'] as Map<String, dynamic>?;
      final alreadyRefunded = sale?['refunded'] == true;
      if (sale?['voided'] == true) {
        showMessage(context, 'この会計は取消済みのため返品できません', MessageType.error);
        return;
      }
      if (alreadyRefunded) {
        if (mounted) {
          showMessage(context, 'この会計はすでに返品済みです', MessageType.error);
        }
        return;
      }
      setState(() {
        _saleData = result;
        final details = result['details'] as List<dynamic>;
        for (final d in details) {
          final id = (d as Map)['id'] as int?;
          if (id != null) _returnQuantities[id] = 0;
        }
      });
    } else {
      showMessage(
        context,
        result['message']?.toString() ?? '会計を取得できませんでした',
        MessageType.error,
      );
    }
  }

  // 数量に応じた返金額（サーバーが支払額から計算した値。1個, 2個, …の順）
  int _refundAmount(Map<dynamic, dynamic> detail, int quantity) {
    if (quantity <= 0) return 0;
    final amounts = detail['refund_amounts'] as List<dynamic>?;
    if (amounts != null && quantity <= amounts.length) {
      return (amounts[quantity - 1] as num).toInt();
    }
    return ((detail['unit_price'] as num?)?.toInt() ?? 0) * quantity;
  }

  // 指定された返品数量から返金合計額を計算する
  int get _totalRefundAmount {
    if (_saleData == null || _saleData!['details'] == null) return 0;
    int total = 0;
    for (final d in _saleData!['details'] as List<dynamic>) {
      final m = d as Map;
      final id = m['id'] as int?;
      final qty = id != null ? (_returnQuantities[id] ?? 0) : 0;
      total += _refundAmount(m, qty);
    }
    return total;
  }

  bool get _hasReturnQuantity => _returnQuantities.values.any((q) => q > 0);

  // 返品しない商品が残るか（残らなければ会計し直すものがない）
  bool get _keepsSomething =>
      (_saleData?['details'] as List<dynamic>? ?? const []).cast<Map>().any(
        (d) =>
            ((d['refundable_quantity'] ?? d['quantity']) as num).toInt() >
            (_returnQuantities[d['id']] ?? 0),
      );

  // 入力内容を検証したうえで返品をサーバーに登録し、返品レシートを印字する
  Future<void> _submitRefund() async {
    if (!_twoAuthenticated) {
      showMessage(context, '2名以上の従業員認証が必要です', MessageType.error);
      return;
    }
    if (_saleData == null || !_hasReturnQuantity) {
      showMessage(context, '返品する数量を1以上指定してください', MessageType.error);
      return;
    }
    final details = <Map<String, dynamic>>[];
    for (final entry in _returnQuantities.entries) {
      if (entry.value > 0) {
        details.add({'saledetail_id': entry.key, 'quantity': entry.value});
      }
    }
    final receiptNumber = _receiptNumberController.text.trim();
    final reissue = _reissue && _keepsSomething;
    setState(() => _submitLoading = true);
    final quoted = await RefundApi.quote(
      receiptNumber: receiptNumber,
      details: details,
      reissue: reissue,
    );
    if (!mounted) return;
    setState(() => _submitLoading = false);
    List<({int method, int amount})>? split;
    if (quoted['success'] == true && quoted['refund_amount'] != null) {
      split = await showRefundConfirmDialog(
        context,
        RefundQuote.fromJson(quoted),
      );
      if (split == null || !mounted) return;
    } else if (reissue) {
      showMessage(
        context,
        quoted['message']?.toString() ?? '会計し直しの金額を確認できませんでした',
        MessageType.error,
      );
      return;
    } else {
      // 見積もりのない以前のサーバーでは、内訳はサーバーが決める
      final ok = await confirm(
        context,
        title: '${yen(_totalRefundAmount)} を返金しますか？',
        message: '返品を登録し、返品レシートを印刷します。',
        okLabel: '返金する',
        danger: true,
      );
      if (!ok || !mounted) return;
    }
    setState(() => _submitLoading = true);
    final result = await RefundApi.createRefund(
      receiptNumber: receiptNumber,
      employeeIds: _employeeIds.whereType<int>().toList(),
      details: details,
      payments: split,
      reissue: reissue,
      localNextReceiptSequence: reissue
          ? int.tryParse(
              await const SecureStore().read(key: 'NextReceiptSequence') ?? '',
            )
          : null,
    );
    if (!mounted) return;
    setState(() => _submitLoading = false);
    // 返品の承認は1回限り。成功後・期限切れのときは認証からやり直す
    if (result['success'] == true ||
        result['code'] == 'operator_approval_required') {
      OperatorApprovals.clear('refund');
      setState(() {
        _employeeIds.fillRange(0, _employeeIds.length, null);
        _employeeNames.fillRange(0, _employeeNames.length, null);
      });
    }
    if (result['success'] == true) {
      // サーバーが決めた返金の決済手段別内訳（元の会計の支払いに応じる）
      final payments = [
        for (final p in (result['payments'] as List<dynamic>?) ?? [])
          (
            method: ((p as Map)['method'] as num?)?.toInt() ?? -1,
            amount: (p['amount'] as num?)?.toInt() ?? 0,
          ),
      ];
      // お客様との間で動くお金（打ち直しでは返金額と異なる）
      final net = [
        for (final p
            in (result['net_payments'] as List<dynamic>?)?.cast<Map>() ??
                const <Map>[])
          (
            method: (p['method'] as num).toInt(),
            amount: (p['amount'] as num).toInt(),
          ),
      ];
      final handed = result['net_payments'] == null ? payments : net;
      final hadCash = handed.any((p) => p.method == 0 && p.amount > 0);
      final receipt =
          result['receipt'] as ReceiptDocument? ??
          await _localReceipt(result, payments);
      final printed = await ReceiptPrinter.printReceipt(
        receipt,
        drawer: hadCash,
      );

      var failed = printed == PrintResult.failed;
      final newSale = result['new_sale'] as Map<String, dynamic>?;
      if (newSale != null) {
        final next = newSale['next_receipt_sequence'];
        if (next != null) {
          await const SecureStore().write(
            key: 'NextReceiptSequence',
            value: '$next',
          );
        }
        final reprinted = await ReceiptPrinter.printReceipt(
          newSale['receipt'] as ReceiptDocument,
        );
        failed = failed || reprinted == PrintResult.failed;
      }

      if (!mounted) return;
      final summary = handed
          .map(
            (p) => '${ReceiptLayout.paymentLabel(p.method)} ${yen(p.amount)}',
          )
          .join('、');
      showMessage(
        context,
        '返品・返金を登録しました。返金: $summary'
        '${newSale == null ? '' : '\n残りの商品を ${yen(newSale['total_amount'] as num?)} で会計し直しました'}'
        '${failed ? '\nレシートを印字できませんでした。「ジャーナル」から印字できます' : ''}',
        failed ? MessageType.warning : MessageType.success,
      );

      // 返品分だけの返金では元の会計の残りがそのまま有効（後から追加で返品できる）
      setState(() {
        _saleData = null;
        _returnQuantities.clear();
      });
    } else {
      showMessage(
        context,
        result['message']?.toString() ?? 'エラーが発生しました',
        MessageType.error,
      );
    }
  }

  // 記録を返さない以前のサーバーでは、画面の内容から返品レシートを作る
  Future<ReceiptDocument> _localReceipt(
    Map<String, dynamic> result,
    List<({int method, int amount})> payments,
  ) async => ReceiptDocuments.localRefund(
    storeName: await ReceiptPrinter.storeName(),
    receiptNumber: result['refund_receipt_number']?.toString() ?? '',
    invoiceNumber:
        await const SecureStore().read(key: 'InvoiceRegistrationNumber') ?? '',
    sale: _saleData!['sale'] as Map<String, dynamic>? ?? const {},
    lines: [
      for (final d in (_saleData!['details'] as List<dynamic>).cast<Map>())
        if ((_returnQuantities[d['id']] ?? 0) > 0)
          {
            'code': d['product_code']?.toString() ?? '',
            'name': d['product_name']?.toString() ?? '',
            'quantity': _returnQuantities[d['id']],
            'unit_price':
                _refundAmount(d, _returnQuantities[d['id']]!) ~/
                _returnQuantities[d['id']]!,
            'subtotal': _refundAmount(d, _returnQuantities[d['id']]!),
            'tax_rate': 0,
            'weight_grams': null,
          },
    ],
    totalAmount:
        (result['total_refund_amount'] as num?)?.toInt() ?? _totalRefundAmount,
    payments: payments,
  );

  // 手順の見出し（番号・題名・終わったかどうか）
  Widget _step(int number, String title, bool done, Widget child) => Padding(
    padding: const EdgeInsets.only(bottom: 14),
    child: Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                CircleAvatar(
                  radius: 16,
                  backgroundColor: done ? AppColors.success : AppColors.primary,
                  foregroundColor: Colors.white,
                  child: done
                      ? const Icon(Icons.check, size: 20)
                      : Text('$number'),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    title,
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            child,
          ],
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final sale = _saleData?['sale'] as Map?;
    return Scaffold(
      appBar: const AppHeader('返品・返金', subtitle: '2人で確認してから返金します'),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          _step(
            1,
            '返品できる人が2人で確認します',
            _twoAuthenticated,
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                for (var i = 0; i < 2; i++)
                  _employeeIds[i] != null
                      ? Chip(
                          avatar: const Icon(
                            Icons.check_circle,
                            color: AppColors.success,
                          ),
                          label: Text('${i + 1}人目: ${_employeeNames[i] ?? ''}'),
                          onDeleted: () => setState(() {
                            _employeeIds[i] = null;
                            _employeeNames[i] = null;
                          }),
                          deleteButtonTooltipMessage: 'やり直す',
                        )
                      : ElevatedButton.icon(
                          onPressed: () => _authenticate(i),
                          icon: const Icon(Icons.person_add),
                          label: Text('${i + 1}人目を確認する'),
                        ),
              ],
            ),
          ),
          _step(
            2,
            'レシートを探します',
            _saleData != null,
            Wrap(
              spacing: 12,
              runSpacing: 12,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                SizedBox(
                  width: 360,
                  child: KeyField(
                    controller: _receiptNumberController,
                    digitsOnly: false,
                    allowKeyboard: true,
                    maxLength: 120,
                    decoration: InputDecoration(
                      labelText: 'レシート番号',
                      hintText: CameraScan.available
                          ? 'レシートのQRを読み取れます'
                          : scannerHint,
                    ),
                    onSubmitted: (_) => _twoAuthenticated ? _loadSale() : null,
                  ),
                ),
                // カメラで読めない端末では出さない（QR 対応のバーコードリーダーで入力欄に読める）
                if (CameraScan.available)
                  OutlinedButton.icon(
                    onPressed: _openQrScanner,
                    icon: const Icon(Icons.qr_code_scanner),
                    label: const Text('QRを読み取る'),
                  ),
                ElevatedButton.icon(
                  onPressed: _saleLoading || !_twoAuthenticated
                      ? null
                      : _loadSale,
                  icon: const Icon(Icons.search),
                  label: Text(_saleLoading ? '探しています…' : '探す'),
                ),
                if (!_twoAuthenticated)
                  const Text(
                    '先に2人の確認をしてください',
                    style: TextStyle(color: AppColors.secondary),
                  ),
              ],
            ),
          ),
          if (_saleData != null)
            _step(
              3,
              '返品する数を選びます',
              _hasReturnQuantity,
              Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    'レシート ${sale?['receipt_number'] ?? ''}　合計 ${yen(sale?['total_amount'] as num?)}',
                    style: const TextStyle(color: AppColors.secondary),
                  ),
                  const SizedBox(height: 8),
                  for (final d in _saleData!['details'] as List<dynamic>)
                    _detailRow(d as Map),
                  const Divider(height: 24),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('全額返金して、残りの商品を会計し直す'),
                    subtitle: const Text('返品しない商品だけの新しいレシートを出します'),
                    value: _reissue && _keepsSomething,
                    onChanged: _keepsSomething
                        ? (v) => setState(() => _reissue = v)
                        : null,
                  ),
                  LabelValue(
                    '返金する金額',
                    yen(_totalRefundAmount),
                    size: 30,
                    bold: true,
                    color: AppColors.danger,
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    height: 64,
                    child: ElevatedButton.icon(
                      onPressed: _submitLoading || !_hasReturnQuantity
                          ? null
                          : _submitRefund,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.danger,
                      ),
                      icon: const Icon(Icons.replay),
                      label: Text(
                        _submitLoading ? '処理しています…' : '返品・返金する',
                        style: const TextStyle(fontSize: 20),
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _detailRow(Map<dynamic, dynamic> m) {
    final id = m['id'] as int?;
    if (id == null) return const SizedBox.shrink();
    final soldQty = (m['quantity'] as num?)?.toInt() ?? 0;
    final unitPrice = (m['unit_price'] as num?)?.toInt() ?? 0;
    // 返品可能数量（部分返品済みの場合は残数）。旧サーバーは販売数にフォールバック
    final refundable = (m['refundable_quantity'] as num?)?.toInt() ?? soldQty;
    final quantity = _returnQuantities[id] ?? 0;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  m['product_name'] as String? ?? '',
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                Text(
                  '${yen(unitPrice)} × $soldQty'
                  '${refundable < soldQty ? '（あと$refundable個まで返品できます）' : ''}',
                  style: const TextStyle(color: AppColors.secondary),
                ),
              ],
            ),
          ),
          QuantityStepper(
            quantity: quantity,
            onMinus: quantity <= 0
                ? null
                : () => setState(() => _returnQuantities[id] = quantity - 1),
            onPlus: quantity >= refundable
                ? null
                : () => setState(() => _returnQuantities[id] = quantity + 1),
          ),
          SizedBox(
            width: 96,
            child: Text(
              quantity == 0 ? '' : yen(_refundAmount(m, quantity)),
              textAlign: TextAlign.right,
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            ),
          ),
        ],
      ),
    );
  }
}
