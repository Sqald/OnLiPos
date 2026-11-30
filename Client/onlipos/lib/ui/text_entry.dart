/// 文字の入力欄（名前・理由・検索など）。
///
/// 指で触れても OS の画面キーボードは出さない（Windows のタッチキーボードなども）。
/// 右端の ⌨ ボタンを押したときだけ、アプリの画面キーボード（[ScreenKeyboard]）を出す。
/// つないだキーボード・バーコードリーダー・OS の日本語入力は、ふつうの入力欄と同じように使える。
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onlipos/ui/key_field.dart';
import 'package:onlipos/ui/screen_keyboard.dart';

class TextEntry extends StatefulWidget {
  const TextEntry({
    super.key,
    required this.controller,
    this.focusNode,
    this.decoration = const InputDecoration(),
    this.obscureText = false,
    this.autofocus = false,
    this.maxLength,
    this.textInputAction,
    this.keyboardLayout = ScreenKeyboardLayout.kana,
    this.allowKana = true,
    this.onChanged,
    this.onSubmitted,
  });

  final TextEditingController controller;
  final FocusNode? focusNode;
  final InputDecoration decoration;
  final bool obscureText;
  final bool autofocus;
  final int? maxLength;
  final TextInputAction? textInputAction;

  /// ⌨ ボタンで最初に出す配列
  final ScreenKeyboardLayout keyboardLayout;

  /// 画面キーボードで、かなを使えるようにする（ID などの欄では false）
  final bool allowKana;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;

  @override
  State<TextEntry> createState() => _TextEntryState();
}

class _TextEntryState extends State<TextEntry> implements ScreenKeyboardTarget {
  FocusNode? _ownFocus;
  final _fieldKey = GlobalKey();

  /// 最後に指で触れた（OS の画面キーボードを出さないよう、文字入力の受け付けを止めておく）
  bool _touch = false;

  FocusNode get _focus => widget.focusNode ?? (_ownFocus ??= FocusNode());
  ScreenKeyboard get _keyboard => ScreenKeyboard.instance;

  @override
  void initState() {
    super.initState();
    _keyboard.addListener(_refresh);
    _focus.addListener(_focusChanged);
  }

  @override
  void didUpdateWidget(TextEntry old) {
    super.didUpdateWidget(old);
    if (old.focusNode != widget.focusNode) {
      (old.focusNode ?? _ownFocus)?.removeListener(_focusChanged);
      _focus.addListener(_focusChanged);
    }
  }

  @override
  void dispose() {
    _keyboard.removeListener(_refresh);
    _keyboard.close(this);
    _focus.removeListener(_focusChanged);
    _ownFocus?.dispose();
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  void _focusChanged() {
    if (_focus.hasFocus) _keyboard.follow(this);
  }

  bool get _keyboardOpen => _keyboard.isOpenFor(this);

  // OS の文字入力を止めている間（指で触れた・画面キーボードが出ている）
  bool get _readOnly => _touch || _keyboardOpen;

  // ---- ScreenKeyboardTarget ----

  @override
  TextEditingController get keyboardController => widget.controller;

  @override
  bool get keyboardAllowsKana => widget.allowKana;

  @override
  ScreenKeyboardLayout get keyboardInitialLayout => widget.keyboardLayout;

  @override
  BuildContext? get keyboardFieldContext => _fieldKey.currentContext;

  @override
  void keyboardInsert(String text) {
    final value = widget.controller.value;
    final selection = value.selection.isValid
        ? value.selection
        : TextSelection.collapsed(offset: value.text.length);
    final next = value.text.replaceRange(selection.start, selection.end, text);
    if (widget.maxLength != null &&
        next.characters.length > widget.maxLength!) {
      return;
    }
    _set(next, selection.start + text.length);
  }

  @override
  void keyboardBackspace() {
    final value = widget.controller.value;
    final selection = value.selection.isValid
        ? value.selection
        : TextSelection.collapsed(offset: value.text.length);
    if (!selection.isCollapsed) {
      _set(
        value.text.replaceRange(selection.start, selection.end, ''),
        selection.start,
      );
      return;
    }
    if (selection.start <= 0) return;
    // サロゲートペア（絵文字など）も1文字として消す
    final before = value.text.substring(0, selection.start).characters;
    final kept = before.skipLast(1).toString();
    _set(kept + value.text.substring(selection.start), kept.length);
  }

  @override
  void keyboardSubmit() {
    _keyboard.close(this);
    if (widget.onSubmitted != null) {
      widget.onSubmitted!(widget.controller.text);
    } else if (widget.textInputAction == TextInputAction.next) {
      _focus.nextFocus();
    }
  }

  void _set(String text, int offset) {
    widget.controller.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: offset),
    );
    widget.onChanged?.call(text);
  }

  // ---- 入力 ----

  void _toggleKeyboard() {
    if (!_focus.hasFocus) _focus.requestFocus();
    _keyboard.toggle(this);
  }

  /// OS の文字入力を止めている間に、つないだキーボードやバーコードリーダーから来た入力
  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (!_readOnly || event is KeyUpEvent) return KeyEventResult.ignored;
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isMetaPressed ||
        keyboard.isAltPressed) {
      return KeyEventResult.ignored;
    }
    if (KeyInput.isEnter(event)) {
      if (event is KeyDownEvent) keyboardSubmit();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.backspace) {
      keyboardBackspace();
      return KeyEventResult.handled;
    }
    final text = event.character;
    if (text == null || text.isEmpty || text.codeUnitAt(0) < 0x20) {
      return KeyEventResult.ignored;
    }
    keyboardInsert(text);
    // キーボードを使い始めたので、OS の文字入力（日本語入力など）に戻す
    if (_touch && !_keyboardOpen) setState(() => _touch = false);
    return KeyEventResult.handled;
  }

  void _pointerDown(PointerDownEvent event) {
    final touch = event.kind == PointerDeviceKind.touch;
    if (touch != _touch) setState(() => _touch = touch);
  }

  @override
  Widget build(BuildContext context) {
    final keyboardButton = IconButton(
      tooltip: _keyboardOpen ? '画面のキーボードを閉じる' : '画面のキーボードで入力',
      icon: Icon(_keyboardOpen ? Icons.keyboard_hide : Icons.keyboard),
      onPressed: _toggleKeyboard,
    );
    final existing = widget.decoration.suffixIcon;
    final decoration = widget.decoration.copyWith(
      suffixIcon: existing == null
          ? keyboardButton
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [existing, keyboardButton],
            ),
    );
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _onKey,
      child: Listener(
        onPointerDown: _pointerDown,
        child: TextField(
          key: _fieldKey,
          controller: widget.controller,
          focusNode: _focus,
          readOnly: _readOnly,
          showCursor: true,
          obscureText: widget.obscureText,
          autofocus: widget.autofocus,
          autocorrect: false,
          enableSuggestions: false,
          maxLength: widget.maxLength,
          textInputAction: widget.textInputAction,
          decoration: decoration.copyWith(counterText: ''),
          onChanged: widget.onChanged,
          onSubmitted: widget.onSubmitted,
        ),
      ),
    );
  }
}
