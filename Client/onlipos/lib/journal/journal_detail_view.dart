/// ジャーナルの1件を表示する画面。
/// 売上・返品は、印字したレシートをそのままの形で表示し、同じ内容で再印字できる。
library;

import 'package:material_ui/material_ui.dart';
import 'package:onlipos/journal/journal_api.dart';
import 'package:onlipos/journal/journal_types.dart';
import 'package:onlipos/operations/common.dart';
import 'package:onlipos/receipt/receipt_document.dart';
import 'package:onlipos/receipt/receipt_layout.dart';
import 'package:onlipos/receipt/receipt_preview.dart';
import 'package:onlipos/receipt/receipt_printer.dart';
import 'package:onlipos/ui/app_header.dart';
import 'package:onlipos/ui/app_theme.dart';
import 'package:onlipos/ui/common.dart';

class JournalDetailView extends StatefulWidget {
  final int employeeId;
  final Map<String, dynamic> summary;

  const JournalDetailView({
    super.key,
    required this.employeeId,
    required this.summary,
  });

  @override
  State<JournalDetailView> createState() => _JournalDetailViewState();
}

class _JournalDetailViewState extends State<JournalDetailView> {
  bool _loading = true;
  String? _error;
  Map<String, dynamic>? _entry;
  ReceiptDocument? _receipt;
  bool _printing = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    final result = await JournalApi.fetchDetail(
      employeeId: widget.employeeId,
      id: widget.summary['id'] as int,
    );
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (result['success'] == true) {
        final entry = result['entry'] as Map<String, dynamic>;
        _entry = entry;
        _receipt =
            entry['receipt'] as ReceiptDocument? ??
            ReceiptDocuments.fromLegacyEntry(entry);
      } else {
        _error = result['message']?.toString() ?? '読み込めませんでした';
      }
    });
  }

  Future<void> _reprint() async {
    final receipt = _receipt;
    if (receipt == null || _printing) return;
    setState(() => _printing = true);
    final result = await ReceiptPrinter.printReceipt(receipt, reprint: true);
    if (!mounted) return;
    setState(() => _printing = false);
    showMessage(
      context,
      result.problem ?? '再印字しました',
      result.ok ? MessageType.success : MessageType.error,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppHeader(
        JournalTypes.label(widget.summary['entry_type']),
        subtitle: 'ジャーナルの詳細',
        actions: [
          if (_receipt != null)
            ElevatedButton.icon(
              onPressed: _printing ? null : _reprint,
              icon: const Icon(Icons.print),
              label: Text(_printing ? '印刷しています…' : 'もう一度印刷する'),
            ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
          ? EmptyState(
              icon: Icons.cloud_off,
              title: '読み込めませんでした',
              message: _error,
              action: ElevatedButton(
                onPressed: _load,
                child: const Text('もう一度読み込む'),
              ),
            )
          : _buildBody(_entry!),
    );
  }

  Widget _buildBody(Map<String, dynamic> entry) {
    final header = _HeaderCard(entry: entry);
    final receipt = _receipt;
    final content = receipt != null
        ? Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (receipt['reconstructed'] == true)
                const Padding(
                  padding: EdgeInsets.only(bottom: 10),
                  child: SizedBox(
                    width: 400,
                    child: Text(
                      '印字内容の記録がない以前の会計です。残っているデータから表示しています（お預かり・お釣りなどは表示できません）。',
                      style: TextStyle(color: AppColors.warning),
                    ),
                  ),
                ),
              ReceiptPreview(lines: ReceiptLayout.lines(receipt)),
            ],
          )
        : _RecordCard(
            type: entry['entry_type']?.toString() ?? '',
            payload: entry['payload'] as Map<String, dynamic>? ?? {},
          );
    return LayoutBuilder(
      builder: (context, box) => SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: box.maxWidth < 900
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  header,
                  const SizedBox(height: 14),
                  Center(child: content),
                ],
              )
            : Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(width: 400, child: header),
                  const SizedBox(width: 20),
                  Expanded(child: Center(child: content)),
                ],
              ),
      ),
    );
  }
}

class _HeaderCard extends StatelessWidget {
  final Map<String, dynamic> entry;
  const _HeaderCard({required this.entry});

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            LabelValue('種類', JournalTypes.label(entry['entry_type'])),
            LabelValue('日時', shortTime(entry['printed_at'])),
            LabelValue('端末', entry['pos_name']?.toString() ?? ''),
            if (entry['employee_name'] != null)
              LabelValue('担当', entry['employee_name'].toString()),
            if (entry['receipt_number'] != null) ...[
              const SizedBox(height: 6),
              const Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  'レシート番号',
                  style: TextStyle(color: AppColors.secondary),
                ),
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: SelectableText(
                  entry['receipt_number'].toString(),
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// レシート以外の記録（レジの開設・点検・精算・入出金・取消・領収書）
class _RecordCard extends StatelessWidget {
  const _RecordCard({required this.type, required this.payload});

  final String type;
  final Map<String, dynamic> payload;

  int _int(String key) => (payload[key] as num?)?.toInt() ?? 0;

  bool _has(String key) =>
      payload[key] != null && payload[key].toString().isNotEmpty;

  Widget _amount(String label, int value, {Color? color}) =>
      LabelValue(label, yen(value), size: 26, bold: true, color: color);

  @override
  Widget build(BuildContext context) {
    final rows = switch (type) {
      'cash_pickup' => [
        _amount('回収金額', _int('pickup_amount')),
        if (_has('pickup_reason'))
          LabelValue('理由', payload['pickup_reason'].toString()),
      ],
      'cash_movement' => [
        LabelValue(
          '種類',
          JournalTypes.movementKinds[payload['kind']] ??
              payload['kind']?.toString() ??
              '',
        ),
        _amount(
          const {'in', 'inbound'}.contains(payload['direction']) ? '入金' : '出金',
          _int('amount'),
        ),
        if (_has('reason')) LabelValue('理由', payload['reason'].toString()),
      ],
      'void' => [
        _amount('取り消した金額', _int('total_amount'), color: AppColors.danger),
        if (_has('void_reason'))
          LabelValue('理由', payload['void_reason'].toString()),
        if (payload['approver_names'] is List)
          LabelValue('確認した人', (payload['approver_names'] as List).join('、')),
        const Divider(),
        for (final d in (payload['details'] as List<dynamic>? ?? []))
          LabelValue(
            '${(d as Map)['product_name']}（${d['quantity']}個）',
            yen(d['subtotal'] as num?),
          ),
      ],
      'receipt_issue' => [
        _amount('金額', _int('total_amount')),
        LabelValue(
          '宛名',
          _has('addressee') ? '${payload['addressee']} 様' : '（空欄）',
        ),
        if (_has('purpose')) LabelValue('但し書き', payload['purpose'].toString()),
        LabelValue('発行', payload['reissue'] == true ? '再発行' : 'はじめて'),
      ],
      _ => _cash(),
    };
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 460),
      child: Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(mainAxisSize: MainAxisSize.min, children: rows),
        ),
      ),
    );
  }

  List<Widget> _cash() {
    final denominations =
        payload['denominations'] as Map<String, dynamic>? ?? {};
    final diff = (payload['diff_amount'] as num?)?.toInt();
    return [
      _amount('数えた現金', _int('total_amount')),
      if (type != 'register_open' && payload['expected_amount'] != null)
        LabelValue('あるはずの金額', yen(_int('expected_amount'))),
      if (type != 'register_open' && diff != null)
        LabelValue(
          '過不足',
          diff == 0 ? 'ぴったりです' : '${diff > 0 ? '+' : ''}${yen(diff)}',
          bold: true,
          color: diff == 0 ? AppColors.success : AppColors.danger,
        ),
      if (payload['z_number'] != null)
        LabelValue('精算No(Z)', '${payload['z_number']}'),
      const Divider(),
      for (final unit in const [10000, 5000, 1000, 500, 100, 50, 10, 5, 1])
        if (((denominations['yen_$unit'] as num?)?.toInt() ?? 0) != 0)
          LabelValue(yen(unit), '${denominations['yen_$unit']} 枚'),
    ];
  }
}
