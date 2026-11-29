/// 文字入力欄を使っていないときは、Windows の日本語入力（IME）を切り離す。
///
/// 日本語入力がオンのままだと、キーが変換に使われてアプリに届かず、
/// バーコードリーダーや、つないだテンキーで入力できなくなるため。
library;

import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

class ImeControl {
  static const channel = MethodChannel('onlipos/ime');
  static bool? _enabled;

  static void attach() {
    if (!Platform.isWindows) return;
    FocusManager.instance.addListener(_update);
    _update();
  }

  /// いまのフォーカスが文字入力欄にあるか
  static bool get isEditingText {
    final context = FocusManager.instance.primaryFocus?.context;
    if (context == null) return false;
    return context.widget is EditableText ||
        context.findAncestorWidgetOfExactType<EditableText>() != null;
  }

  static void _update() {
    final enabled = isEditingText;
    if (enabled == _enabled) return;
    _enabled = enabled;
    channel.invokeMethod<void>('setEnabled', enabled).catchError((Object e) {
      // 対応していない実行環境では何もしない
      debugPrint('IME control is unavailable: $e');
    });
  }
}
