/// 番号・金額・コードの入力欄。
///
/// 画面のキーボード（タッチキーボード）を出さないよう、OSから文字入力欄に見えない部品として作っている
/// （Windows は `TextInputType.none` を指定しても、文字入力欄に触れるとキーボードを出す）。
/// 入力は、テンキー（[NumPad]）・つないだキーボード・バーコードリーダーから受け取る。
/// 英字などが必要な欄は [allowKeyboard] にすると、右端のボタンで画面のキーボードに切り替えられる。
library;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onlipos/ui/app_theme.dart';

/// テンキーとキーボードで共通の、1文字ずつの入力
class KeyInput {
  /// 全角の英数記号を半角にする
  static String normalize(String text) => String.fromCharCodes(
    text.runes.map((c) => c >= 0xFF01 && c <= 0xFF5E ? c - 0xFEE0 : c),
  );

  /// 選択中（最初に入っている値など）なら置き換え、そうでなければ末尾に足す。入力できたら true
  static bool type(
    TextEditingController controller,
    String text, {
    int? maxLength,
    bool number = false,
  }) {
    final selection = controller.selection;
    final replace =
        selection.isValid &&
        !selection.isCollapsed &&
        controller.text.isNotEmpty;
    var next = replace ? text : controller.text + text;
    if (number) next = next.replaceFirst(RegExp(r'^0+(?=\d)'), '');
    if (maxLength != null && next.length > maxLength) return false;
    set(controller, next);
    return true;
  }

  static void set(TextEditingController controller, String text) =>
      controller.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );

  static void backspace(TextEditingController controller) {
    final selection = controller.selection;
    final text = controller.text;
    if (text.isEmpty) return;
    final all = selection.isValid && !selection.isCollapsed;
    set(controller, all ? '' : text.substring(0, text.length - 1));
  }

  /// 打ち始めたら置き換わるように、全体を選択した状態にする
  static void selectAll(TextEditingController controller) =>
      controller.selection = TextSelection(
        baseOffset: 0,
        extentOffset: controller.text.length,
      );

  static final _numpad = {
    LogicalKeyboardKey.numpad0: '0',
    LogicalKeyboardKey.numpad1: '1',
    LogicalKeyboardKey.numpad2: '2',
    LogicalKeyboardKey.numpad3: '3',
    LogicalKeyboardKey.numpad4: '4',
    LogicalKeyboardKey.numpad5: '5',
    LogicalKeyboardKey.numpad6: '6',
    LogicalKeyboardKey.numpad7: '7',
    LogicalKeyboardKey.numpad8: '8',
    LogicalKeyboardKey.numpad9: '9',
  };

  /// キーが表す文字（制御文字は null）
  static String? character(KeyEvent event) {
    final text = event.character ?? _numpad[event.logicalKey];
    if (text == null || text.isEmpty) return null;
    final code = text.codeUnitAt(0);
    return code < 0x20 || code == 0x7F ? null : normalize(text);
  }

  static bool isEnter(KeyEvent event) =>
      event.logicalKey == LogicalKeyboardKey.enter ||
      event.logicalKey == LogicalKeyboardKey.numpadEnter;
}

class KeyField extends StatefulWidget {
  const KeyField({
    super.key,
    required this.controller,
    this.focusNode,
    this.autofocus = false,
    this.decoration = const InputDecoration(),
    this.style,
    this.textAlign = TextAlign.left,
    this.obscureText = false,
    this.digitsOnly = true,
    this.number = false,
    this.allowKeyboard = false,
    this.maxLength,
    this.onChanged,
    this.onSubmitted,
    this.onTouch,
  });

  final TextEditingController controller;
  final FocusNode? focusNode;
  final bool autofocus;
  final InputDecoration decoration;
  final TextStyle? style;
  final TextAlign textAlign;
  final bool obscureText;

  /// 数字だけを受け付ける
  final bool digitsOnly;

  /// 数量・金額として扱い、先頭の 0 を取り除く
  final bool number;

  /// 画面のキーボードに切り替えるボタンを出す（英字などを使う欄）
  final bool allowKeyboard;
  final int? maxLength;
  final ValueChanged<String>? onChanged;
  final ValueChanged<String>? onSubmitted;

  /// 指で触れたとき（テンキーを別に開く場合など）
  final VoidCallback? onTouch;

  @override
  State<KeyField> createState() => _KeyFieldState();
}

class _KeyFieldState extends State<KeyField> {
  FocusNode? _ownFocus;
  final _softFocus = FocusNode();
  bool _soft = false;

  FocusNode get _focus => widget.focusNode ?? (_ownFocus ??= FocusNode());

  @override
  void initState() {
    super.initState();
    _focus.addListener(_refresh);
    widget.controller.addListener(_refresh);
  }

  @override
  void didUpdateWidget(KeyField old) {
    super.didUpdateWidget(old);
    if (old.focusNode != widget.focusNode) {
      (old.focusNode ?? _ownFocus)?.removeListener(_refresh);
      _focus.addListener(_refresh);
    }
    if (old.controller != widget.controller) {
      old.controller.removeListener(_refresh);
      widget.controller.addListener(_refresh);
    }
  }

  @override
  void dispose() {
    _focus.removeListener(_refresh);
    widget.controller.removeListener(_refresh);
    _ownFocus?.dispose();
    _softFocus.dispose();
    super.dispose();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  void _changed() => widget.onChanged?.call(widget.controller.text);

  void _type(String text) {
    var value = KeyInput.normalize(text);
    if (widget.digitsOnly) value = value.replaceAll(RegExp(r'[^0-9]'), '');
    if (value.isEmpty) return;
    if (KeyInput.type(
      widget.controller,
      value,
      maxLength: widget.maxLength,
      number: widget.number,
    )) {
      _changed();
    }
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text?.trim();
    if (text != null && mounted) _type(text.replaceAll(RegExp(r'\s'), ''));
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed || keyboard.isMetaPressed) {
      if (event.logicalKey != LogicalKeyboardKey.keyV) {
        return KeyEventResult.ignored;
      }
      if (event is KeyDownEvent) _paste();
      return KeyEventResult.handled;
    }
    if (keyboard.isAltPressed) return KeyEventResult.ignored;

    if (KeyInput.isEnter(event)) {
      if (widget.onSubmitted == null) return KeyEventResult.ignored;
      if (event is KeyDownEvent) widget.onSubmitted!(widget.controller.text);
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.backspace) {
      KeyInput.backspace(widget.controller);
      _changed();
      return KeyEventResult.handled;
    }
    if (event.logicalKey == LogicalKeyboardKey.delete) {
      KeyInput.set(widget.controller, '');
      _changed();
      return KeyEventResult.handled;
    }
    final text = KeyInput.character(event);
    if (text == null) return KeyEventResult.ignored;
    _type(text);
    return KeyEventResult.handled;
  }

  void _toggleKeyboard() {
    setState(() => _soft = !_soft);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) (_soft ? _softFocus : _focus).requestFocus();
    });
  }

  InputDecoration get _decoration => widget.allowKeyboard
      ? widget.decoration.copyWith(
          suffixIcon: IconButton(
            tooltip: _soft ? '画面のキーボードを閉じる' : '文字のキーボードで入力',
            icon: Icon(_soft ? Icons.keyboard_hide : Icons.keyboard),
            onPressed: _toggleKeyboard,
          ),
        )
      : widget.decoration;

  @override
  Widget build(BuildContext context) {
    if (_soft) {
      return TextField(
        controller: widget.controller,
        focusNode: _softFocus,
        obscureText: widget.obscureText,
        autocorrect: false,
        enableSuggestions: false,
        keyboardType: TextInputType.visiblePassword,
        maxLength: widget.maxLength,
        style: widget.style,
        textAlign: widget.textAlign,
        decoration: _decoration.copyWith(counterText: ''),
        onChanged: widget.onChanged,
        onSubmitted: widget.onSubmitted,
      );
    }

    final theme = Theme.of(context);
    final style = theme.textTheme.bodyLarge!.merge(widget.style);
    final text = widget.controller.text;
    final shown = widget.obscureText ? '●' * text.length : text;
    final selection = widget.controller.selection;
    final selected =
        _focus.hasFocus &&
        text.isNotEmpty &&
        selection.isValid &&
        !selection.isCollapsed;
    final caret = Container(
      width: 2,
      height: (style.fontSize ?? 16) * 1.1,
      color: _focus.hasFocus && !selected
          ? AppColors.primary
          : Colors.transparent,
    );

    return Focus(
      focusNode: _focus,
      autofocus: widget.autofocus,
      onKeyEvent: _onKey,
      child: Semantics(
        label: widget.decoration.labelText ?? widget.decoration.hintText,
        value: widget.obscureText ? null : text,
        focusable: true,
        focused: _focus.hasFocus,
        onTap: _focus.requestFocus,
        child: MouseRegion(
          cursor: SystemMouseCursors.text,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            excludeFromSemantics: true,
            onTapUp: (details) {
              _focus.requestFocus();
              if (details.kind == PointerDeviceKind.touch) {
                widget.onTouch?.call();
              }
            },
            child: InputDecorator(
              decoration: _decoration.applyDefaults(theme.inputDecorationTheme),
              isFocused: _focus.hasFocus,
              isEmpty: text.isEmpty,
              textAlign: widget.textAlign,
              baseStyle: style,
              child: Row(
                mainAxisAlignment: switch (widget.textAlign) {
                  TextAlign.right || TextAlign.end => MainAxisAlignment.end,
                  TextAlign.center => MainAxisAlignment.center,
                  _ => MainAxisAlignment.start,
                },
                children: [
                  Flexible(
                    child: Text(
                      shown,
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.fade,
                      style: selected
                          ? style.copyWith(
                              backgroundColor: AppColors.primary.withValues(
                                alpha: 0.25,
                              ),
                            )
                          : style,
                    ),
                  ),
                  caret,
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
