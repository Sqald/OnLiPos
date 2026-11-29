/// 客用表示（お客様に向けた2つ目の画面）の表示内容と画面。
library;

import 'package:material_ui/material_ui.dart';
import 'package:onlipos/ui/app_theme.dart';
import 'package:onlipos/ui/common.dart';

class CustomerDisplayLine {
  final String name;
  final int quantity;
  final int subtotal;

  const CustomerDisplayLine(this.name, this.quantity, this.subtotal);

  Map<String, dynamic> toJson() => {
    'name': name,
    'quantity': quantity,
    'subtotal': subtotal,
  };

  factory CustomerDisplayLine.fromJson(Map<String, dynamic> json) =>
      CustomerDisplayLine(
        json['name']?.toString() ?? '',
        (json['quantity'] as num?)?.toInt() ?? 0,
        (json['subtotal'] as num?)?.toInt() ?? 0,
      );
}

class CustomerDisplayState {
  final String storeName;

  /// 新しく読み取った商品が先頭
  final List<CustomerDisplayLine> items;
  final int total;

  /// 会計が終わったとき（お預かり・お釣り）
  final int? paid;
  final int? change;

  const CustomerDisplayState({
    this.storeName = '',
    this.items = const [],
    this.total = 0,
    this.paid,
    this.change,
  });

  bool get isThanks => change != null;

  Map<String, dynamic> toJson() => {
    'store_name': storeName,
    'items': items.map((i) => i.toJson()).toList(),
    'total': total,
    'paid': paid,
    'change': change,
  };

  factory CustomerDisplayState.fromJson(Map<String, dynamic> json) =>
      CustomerDisplayState(
        storeName: json['store_name']?.toString() ?? '',
        items: (json['items'] as List? ?? const [])
            .whereType<Map<String, dynamic>>()
            .map(CustomerDisplayLine.fromJson)
            .toList(),
        total: (json['total'] as num?)?.toInt() ?? 0,
        paid: (json['paid'] as num?)?.toInt(),
        change: (json['change'] as num?)?.toInt(),
      );
}

class CustomerDisplayScreen extends StatelessWidget {
  final CustomerDisplayState state;

  const CustomerDisplayScreen({super.key, required this.state});

  static const _background = Color(0xFF161C69);
  static const _accent = Color(0xFF7CC2FF);

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: _background,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, box) {
            final scale = (box.maxHeight / 720).clamp(0.6, 2.0);
            if (state.isThanks) return _thanks(scale);
            if (state.items.isEmpty) return _idle(scale);
            return _cart(scale);
          },
        ),
      ),
    );
  }

  Widget _idle(double scale) => Center(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        ClipRRect(
          borderRadius: BorderRadius.circular(24 * scale),
          child: Image.asset(
            'assets/icon/icon.png',
            width: 160 * scale,
            height: 160 * scale,
            errorBuilder: (_, _, _) => const SizedBox.shrink(),
          ),
        ),
        SizedBox(height: 32 * scale),
        if (state.storeName.isNotEmpty)
          Text(
            state.storeName,
            textAlign: TextAlign.center,
            style: TextStyle(color: Colors.white, fontSize: 40 * scale),
          ),
        SizedBox(height: 12 * scale),
        Text(
          'いらっしゃいませ',
          style: TextStyle(
            color: _accent,
            fontSize: 56 * scale,
            fontWeight: FontWeight.bold,
          ),
        ),
      ],
    ),
  );

  Widget _cart(double scale) => Padding(
    padding: EdgeInsets.all(32 * scale),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          // 入り切らない古い行は下に隠れる（スクロールはしない）
          child: ClipRect(
            child: ListView(
              physics: const NeverScrollableScrollPhysics(),
              children: [
                for (final (i, line) in state.items.take(8).indexed)
                  Container(
                    padding: EdgeInsets.symmetric(vertical: 12 * scale),
                    decoration: const BoxDecoration(
                      border: Border(
                        bottom: BorderSide(color: Color(0x33FFFFFF)),
                      ),
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            line.name,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: i == 0 ? Colors.white : Colors.white70,
                              fontSize: (i == 0 ? 34 : 28) * scale,
                              fontWeight: i == 0
                                  ? FontWeight.bold
                                  : FontWeight.normal,
                            ),
                          ),
                        ),
                        Text(
                          '×${line.quantity}',
                          style: TextStyle(
                            color: Colors.white70,
                            fontSize: 26 * scale,
                          ),
                        ),
                        SizedBox(
                          width: 220 * scale,
                          child: Text(
                            yen(line.subtotal),
                            textAlign: TextAlign.right,
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 30 * scale,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
        _totalRow('合計', state.total, scale, big: true),
      ],
    ),
  );

  Widget _thanks(double scale) => Center(
    child: Padding(
      padding: EdgeInsets.all(32 * scale),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            'ありがとうございました',
            style: TextStyle(
              color: _accent,
              fontSize: 56 * scale,
              fontWeight: FontWeight.bold,
            ),
          ),
          SizedBox(height: 40 * scale),
          SizedBox(
            width: 640 * scale,
            child: Column(
              children: [
                _totalRow('合計', state.total, scale),
                if (state.paid != null && state.paid! > 0)
                  _totalRow('お預かり', state.paid!, scale),
                if (state.change! > 0)
                  _totalRow('お釣り', state.change!, scale, big: true),
              ],
            ),
          ),
        ],
      ),
    ),
  );

  Widget _totalRow(
    String label,
    int amount,
    double scale, {
    bool big = false,
  }) => Padding(
    padding: EdgeInsets.symmetric(vertical: 8 * scale),
    child: Row(
      children: [
        Text(
          label,
          style: TextStyle(color: Colors.white70, fontSize: 32 * scale),
        ),
        const Spacer(),
        Text(
          yen(amount),
          style: TextStyle(
            color: big ? Colors.white : AppColors.line,
            fontSize: (big ? 72 : 40) * scale,
            fontWeight: FontWeight.bold,
          ),
        ),
      ],
    ),
  );
}
