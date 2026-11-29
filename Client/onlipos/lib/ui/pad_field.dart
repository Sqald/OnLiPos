/// 数量・金額の入力欄。指で触れるとテンキーが開き、つないだキーボードからはそのまま入力できる。
library;

import 'package:material_ui/material_ui.dart';
import 'package:onlipos/ui/amount_dialog.dart';
import 'package:onlipos/ui/key_field.dart';

class PadField extends StatelessWidget {
  const PadField({
    super.key,
    required this.controller,
    required this.title,
    this.focusNode,
    this.autofocus = false,
    this.decoration = const InputDecoration(),
    this.style,
    this.prefix = '',
    this.suffix = '',
    this.maxLength = 8,
    this.onChanged,
    this.onSubmitted,
  });

  final TextEditingController controller;

  /// テンキーの見出し
  final String title;
  final FocusNode? focusNode;
  final bool autofocus;
  final InputDecoration decoration;
  final TextStyle? style;
  final String prefix;
  final String suffix;
  final int maxLength;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;

  Future<void> _open(BuildContext context) async {
    final text = await showNumberDialog(
      context,
      title: title,
      initial: controller.text,
      prefix: prefix,
      suffix: suffix,
      maxLength: maxLength,
      number: true,
    );
    if (text == null) return;
    KeyInput.set(controller, text);
    onChanged?.call(text);
  }

  @override
  Widget build(BuildContext context) => KeyField(
    controller: controller,
    focusNode: focusNode,
    autofocus: autofocus,
    number: true,
    maxLength: maxLength,
    textAlign: TextAlign.right,
    style: style ?? const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
    decoration: decoration.copyWith(
      prefixText: prefix.isEmpty ? null : prefix,
      suffixText: suffix.isEmpty ? null : suffix,
    ),
    onChanged: onChanged,
    onSubmitted: onSubmitted,
    onTouch: () => _open(context),
  );
}
