/// キーボードとして動くバーコードリーダーの入力を、1件のコードにまとめる。
library;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:onlipos/ui/key_field.dart';

class ScannerBuffer {
  ScannerBuffer(this.onScan, {DateTime Function()? now})
    : _now = now ?? DateTime.now;

  final void Function(String code) onScan;
  final DateTime Function() _now;

  /// これより間が空いたら、前の入力（誤って押したキーなど）は捨てる
  static const gap = Duration(seconds: 3);

  String _buffer = '';
  DateTime _last = DateTime.fromMillisecondsSinceEpoch(0);

  /// リーダーの設定により、最後に Enter のほか Tab が送られることもある
  KeyEventResult handle(KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed) {
      return KeyEventResult.ignored;
    }
    final now = _now();
    if (now.difference(_last) > gap) _buffer = '';
    _last = now;

    if (KeyInput.isEnter(event) || event.logicalKey == LogicalKeyboardKey.tab) {
      final code = _buffer.trim();
      _buffer = '';
      if (code.isEmpty) {
        return KeyInput.isEnter(event)
            ? KeyEventResult.handled
            : KeyEventResult.ignored;
      }
      onScan(code);
      return KeyEventResult.handled;
    }
    final text = KeyInput.character(event);
    if (text == null) return KeyEventResult.ignored;
    _buffer += text;
    return KeyEventResult.handled;
  }
}
