/// キーの割り当て。POS 用の特殊キーボード（F13〜F24 や名前のないキーを送るもの）のキーにも、
/// 「お会計へ」「すべて取り消す」や「この商品を1つ足す」を割り当てられる。
///
/// キーは物理的な位置（USB HID の使用番号）と Ctrl / Alt / Shift の組み合わせで覚える。
/// 文字を入力するキー（英数字など）はバーコードリーダーの入力と区別できないため、
/// Ctrl か Alt と一緒に押すときだけ割り当てられる。端末ごとに SecureStore に保存する。
library;

import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:onlipos/storage/secure_store.dart';
import 'package:onlipos/ui/key_field.dart';

class KeyAction {
  static const subtotal = 'subtotal';
  static const clear = 'clear';
  static const hold = 'hold';
  static const code = 'code';
  static const back = 'back';
  static const productPrefix = 'product:';

  static const labels = {
    subtotal: 'お会計へ（ホスト機へ送る）',
    clear: 'すべて取り消す',
    hold: '保留する / 保留を呼び出す',
    code: 'コードを入力',
    back: '前の画面に戻る',
  };

  static String label(String action) => action.startsWith(productPrefix)
      ? '商品を1つ足す（${action.substring(productPrefix.length)}）'
      : labels[action] ?? action;

  static String? productCode(String action) => action.startsWith(productPrefix)
      ? action.substring(productPrefix.length)
      : null;
}

class KeyBinding {
  const KeyBinding({
    required this.usage,
    required this.label,
    required this.action,
    this.ctrl = false,
    this.alt = false,
    this.shift = false,
  });

  factory KeyBinding.fromJson(Map<String, dynamic> json) => KeyBinding(
    usage: (json['usage'] as num).toInt(),
    label: '${json['label']}',
    action: '${json['action']}',
    ctrl: json['ctrl'] == true,
    alt: json['alt'] == true,
    shift: json['shift'] == true,
  );

  /// 物理キーの USB HID 使用番号
  final int usage;
  final String label;
  final String action;
  final bool ctrl;
  final bool alt;
  final bool shift;

  String get keyName =>
      [if (ctrl) 'Ctrl', if (alt) 'Alt', if (shift) 'Shift', label].join(' + ');

  bool sameKey(KeyBinding other) =>
      usage == other.usage &&
      ctrl == other.ctrl &&
      alt == other.alt &&
      shift == other.shift;

  Map<String, dynamic> toJson() => {
    'usage': usage,
    'label': label,
    'action': action,
    'ctrl': ctrl,
    'alt': alt,
    'shift': shift,
  };
}

class KeyBindings {
  KeyBindings._();
  static final instance = KeyBindings._();

  static const _key = 'KeyBindings';
  static const _storage = SecureStore();

  List<KeyBinding> _bindings = const [];
  List<KeyBinding> get bindings => _bindings;

  Future<void> load() async {
    try {
      final text = await _storage.read(key: _key);
      _bindings = text == null || text.isEmpty
          ? const []
          : (jsonDecode(text) as List<dynamic>)
                .map((e) => KeyBinding.fromJson(e as Map<String, dynamic>))
                .toList();
    } catch (_) {
      _bindings = const [];
    }
  }

  Future<void> _save(List<KeyBinding> list) async {
    _bindings = List.unmodifiable(list);
    await _storage.write(
      key: _key,
      value: jsonEncode(list.map((b) => b.toJson()).toList()),
    );
  }

  /// 同じキーの割り当てがあれば置き換える
  Future<void> put(KeyBinding binding) =>
      _save([..._bindings.where((b) => !b.sameKey(binding)), binding]);

  Future<void> remove(KeyBinding binding) =>
      _save(_bindings.where((b) => !b.sameKey(binding)).toList());

  /// 押されたキーに割り当てた操作（なければ null）
  String? actionFor(KeyEvent event) {
    if (event is! KeyDownEvent || _bindings.isEmpty) return null;
    final pressed = capture(event, check: false);
    if (pressed == null) return null;
    return _bindings.where((b) => b.sameKey(pressed)).firstOrNull?.action;
  }

  /// 押されたキーを割り当て用に読み取る。[check] のときは、割り当てられないキーなら null
  static KeyBinding? capture(
    KeyEvent event, {
    String action = '',
    bool check = true,
  }) {
    if (event is! KeyDownEvent) return null;
    final key = event.logicalKey;
    if (_modifierKeys.contains(key)) return null;
    final keyboard = HardwareKeyboard.instance;
    final ctrl = keyboard.isControlPressed;
    final alt = keyboard.isAltPressed;
    final shift = keyboard.isShiftPressed;
    if (check && !assignable(event, ctrl: ctrl, alt: alt)) return null;
    final usage = event.physicalKey.usbHidUsage;
    final label = key.keyLabel.isNotEmpty
        ? key.keyLabel
        : event.physicalKey.debugName ??
              'キー 0x${usage.toRadixString(16).toUpperCase()}';
    return KeyBinding(
      usage: usage,
      label: label,
      action: action,
      ctrl: ctrl,
      alt: alt,
      shift: shift,
    );
  }

  /// 文字を入れるキー・Enter・Tab などは、Ctrl / Alt と一緒のときだけ割り当てられる
  static bool assignable(
    KeyEvent event, {
    required bool ctrl,
    required bool alt,
  }) {
    if (ctrl || alt) return true;
    if (KeyInput.character(event) != null) return false;
    return !_reservedKeys.contains(event.logicalKey);
  }

  static final _reservedKeys = {
    LogicalKeyboardKey.enter,
    LogicalKeyboardKey.numpadEnter,
    LogicalKeyboardKey.tab,
    LogicalKeyboardKey.escape,
    LogicalKeyboardKey.backspace,
    LogicalKeyboardKey.delete,
    LogicalKeyboardKey.space,
    LogicalKeyboardKey.arrowUp,
    LogicalKeyboardKey.arrowDown,
    LogicalKeyboardKey.arrowLeft,
    LogicalKeyboardKey.arrowRight,
  };

  static final _modifierKeys = {
    LogicalKeyboardKey.controlLeft,
    LogicalKeyboardKey.controlRight,
    LogicalKeyboardKey.altLeft,
    LogicalKeyboardKey.altRight,
    LogicalKeyboardKey.shiftLeft,
    LogicalKeyboardKey.shiftRight,
    LogicalKeyboardKey.metaLeft,
    LogicalKeyboardKey.metaRight,
    LogicalKeyboardKey.capsLock,
  };
}
