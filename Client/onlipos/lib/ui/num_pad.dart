/// 指で押しやすい数字入力（テンキー）。つなげたキーボードやバーコードリーダーからも入力できる。
library;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:onlipos/ui/app_theme.dart';
import 'package:onlipos/ui/key_field.dart';

class NumPad extends StatelessWidget {
  const NumPad({
    super.key,
    required this.controller,
    this.maxLength = 9,
    this.keyHeight = 58,
    this.showDoubleZero = false,
    this.onChanged,
  });

  final TextEditingController controller;
  final int maxLength;
  final double keyHeight;

  /// 金額の入力では「00」を出す（番号の入力では「消す」だけ）
  final bool showDoubleZero;
  final VoidCallback? onChanged;

  void _type(String text) {
    if (KeyInput.type(
      controller,
      text,
      maxLength: maxLength,
      number: showDoubleZero,
    )) {
      _done();
    }
  }

  void _clear() {
    KeyInput.set(controller, '');
    _done();
  }

  void _backspace() {
    KeyInput.backspace(controller);
    _done();
  }

  void _done() {
    HapticFeedback.selectionClick();
    onChanged?.call();
  }

  @override
  Widget build(BuildContext context) {
    Widget key(
      String label, {
      VoidCallback? onTap,
      Widget? child,
      Color? color,
    }) => Expanded(
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: SizedBox(
          height: keyHeight,
          child: Material(
            color: color ?? AppColors.surface,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(10),
              side: const BorderSide(color: AppColors.line),
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              // フォーカスを奪うと、つないだキーボードの入力先が変わってしまう
              canRequestFocus: false,
              onTap: onTap ?? () => _type(label),
              child: Center(
                child:
                    child ??
                    Text(
                      label,
                      style: const TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
              ),
            ),
          ),
        ),
      ),
    );

    // 押しても、入力欄の選択が外れないようにする（Windows では入力欄の外を押すと外れる）
    return TextFieldTapRegion(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final row in const [
            ['7', '8', '9'],
            ['4', '5', '6'],
            ['1', '2', '3'],
          ])
            Row(children: [for (final n in row) key(n)]),
          Row(
            children: [
              showDoubleZero
                  ? key('00')
                  : key(
                      '全部消す',
                      onTap: _clear,
                      color: const Color(0xFFEEF1F6),
                      child: const Text('クリア', style: TextStyle(fontSize: 16)),
                    ),
              key('0'),
              key(
                '1文字消す',
                onTap: _backspace,
                color: const Color(0xFFEEF1F6),
                child: const Icon(
                  Icons.backspace_outlined,
                  semanticLabel: '1文字消す',
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}
