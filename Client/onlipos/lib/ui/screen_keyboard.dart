/// アプリの中の画面キーボード（英字・数字と記号・かな）。
///
/// 入力欄の ⌨ ボタンを押したときだけ、画面の下に出す。入力欄に触れただけでは出さない
/// （OS の画面キーボードも出さない）。どの OS でも同じように動く。
/// 漢字への変換はできない（つないだキーボードと OS の日本語入力を使う）。
///
/// 出ている間は、ほかの画面部品には OS のキーボードと同じく下の余白（viewInsets）として見せるので、
/// Scaffold やダイアログは自動で上に詰まる。
library;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onlipos/ui/app_theme.dart';

enum ScreenKeyboardLayout { alphabet, symbols, kana }

/// 画面キーボードの入力先（TextEntry / KeyField）
abstract class ScreenKeyboardTarget {
  TextEditingController get keyboardController;

  /// かなを入力できる欄か（番号・コードの欄では出さない）
  bool get keyboardAllowsKana;

  ScreenKeyboardLayout get keyboardInitialLayout;

  void keyboardInsert(String text);
  void keyboardBackspace();

  /// 改行・決定キー
  void keyboardSubmit();

  /// 出したとき、入力欄が見えるようにする
  BuildContext? get keyboardFieldContext;
}

class ScreenKeyboard extends ChangeNotifier {
  ScreenKeyboard._();
  static final instance = ScreenKeyboard._();

  ScreenKeyboardTarget? _target;
  ScreenKeyboardLayout _layout = ScreenKeyboardLayout.alphabet;
  bool _shift = false;
  bool _katakana = false;

  ScreenKeyboardTarget? get target => _target;
  bool get visible => _target != null;
  ScreenKeyboardLayout get layout => _layout;
  bool get shift => _shift;
  bool get katakana => _katakana;

  bool isOpenFor(ScreenKeyboardTarget target) => identical(_target, target);

  void open(ScreenKeyboardTarget target) {
    final changed = !identical(_target, target);
    _target = target;
    if (changed) {
      _layout = target.keyboardInitialLayout;
      if (_layout == ScreenKeyboardLayout.kana && !target.keyboardAllowsKana) {
        _layout = ScreenKeyboardLayout.alphabet;
      }
      _shift = false;
    }
    notifyListeners();
    // キーボードの分だけ画面が詰まってから、入力欄が見えるようにする
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final context = target.keyboardFieldContext;
      if (context != null && context.mounted) {
        Scrollable.ensureVisible(
          context,
          alignment: 0.5,
          duration: const Duration(milliseconds: 150),
        );
      }
    });
  }

  /// キーボードが出ている間に別の入力欄へ移ったら、そちらに入力する
  void follow(ScreenKeyboardTarget target) {
    if (visible && !identical(_target, target)) open(target);
  }

  void close([ScreenKeyboardTarget? target]) {
    if (target != null && !identical(_target, target)) return;
    if (_target == null) return;
    _target = null;
    notifyListeners();
  }

  void toggle(ScreenKeyboardTarget target) =>
      isOpenFor(target) ? close() : open(target);

  void setLayout(ScreenKeyboardLayout layout) {
    _layout = layout;
    _shift = false;
    notifyListeners();
  }

  void toggleShift() {
    _shift = !_shift;
    notifyListeners();
  }

  void toggleKatakana() {
    _katakana = !_katakana;
    notifyListeners();
  }

  void type(String text) {
    final target = _target;
    if (target == null) return;
    HapticFeedback.selectionClick();
    var value = text;
    if (_layout == ScreenKeyboardLayout.alphabet && _shift) {
      value = value.toUpperCase();
      _shift = false;
      notifyListeners();
    }
    if (_layout == ScreenKeyboardLayout.kana && _katakana) {
      value = toKatakana(value);
    }
    target.keyboardInsert(value);
  }

  void backspace() {
    HapticFeedback.selectionClick();
    _target?.keyboardBackspace();
  }

  void submit() => _target?.keyboardSubmit();

  /// 「゛゜小」: 直前の1文字を 濁点 → 半濁点 → 小さい字 → もとの字 の順に変える
  void modifyLast() {
    final target = _target;
    if (target == null) return;
    final controller = target.keyboardController;
    final selection = controller.selection;
    final end = selection.isValid ? selection.start : controller.text.length;
    if (end <= 0) return;
    final last = controller.text.substring(end - 1, end);
    final next = nextVariant(last);
    if (next == null) return;
    HapticFeedback.selectionClick();
    target.keyboardBackspace();
    target.keyboardInsert(next);
  }

  /// テストで状態を戻す
  @visibleForTesting
  void reset() {
    _target = null;
    _layout = ScreenKeyboardLayout.alphabet;
    _shift = false;
    _katakana = false;
  }

  static const _variants = [
    'かが', 'きぎ', 'くぐ', 'けげ', 'こご', //
    'さざ', 'しじ', 'すず', 'せぜ', 'そぞ',
    'ただ', 'ちぢ', 'つっづ', 'てで', 'とど',
    'はばぱ', 'ひびぴ', 'ふぶぷ', 'へべぺ', 'ほぼぽ',
    'あぁ', 'いぃ', 'うぅゔ', 'えぇ', 'おぉ',
    'やゃ', 'ゆゅ', 'よょ', 'わゎ',
  ];

  /// 「゛゜小」で次に変わる字（変えられない字は null）
  static String? nextVariant(String char) {
    final kata = char != toHiragana(char);
    final hira = toHiragana(char);
    for (final group in _variants) {
      final i = group.indexOf(hira);
      if (i < 0) continue;
      final next = group[(i + 1) % group.length];
      return kata ? toKatakana(next) : next;
    }
    return null;
  }

  static String toKatakana(String text) => String.fromCharCodes(
    text.runes.map((c) => c >= 0x3041 && c <= 0x3096 ? c + 0x60 : c),
  );

  static String toHiragana(String text) => String.fromCharCodes(
    text.runes.map((c) => c >= 0x30A1 && c <= 0x30F6 ? c - 0x60 : c),
  );
}

/// MaterialApp.builder で、すべての画面の下に画面キーボードを置けるようにする
class ScreenKeyboardHost extends StatelessWidget {
  const ScreenKeyboardHost({super.key, required this.child});

  final Widget child;

  static double keyHeightFor(Size size) => size.height >= 700
      ? 54.0
      : size.height >= 500
      ? 44.0
      : 34.0;

  /// キーボードの高さ（英字・記号は5段、かなは6段）
  static double heightFor(Size size, ScreenKeyboardLayout layout) {
    final rows = layout == ScreenKeyboardLayout.kana ? 6 : 5;
    return (keyHeightFor(size) + 4) * rows + 16;
  }

  @override
  Widget build(BuildContext context) {
    final keyboard = ScreenKeyboard.instance;
    return ListenableBuilder(
      listenable: keyboard,
      builder: (context, _) {
        if (!keyboard.visible) return child;
        final media = MediaQuery.of(context);
        final height = heightFor(media.size, keyboard.layout);
        return Stack(
          children: [
            MediaQuery(
              data: media.copyWith(
                viewInsets: media.viewInsets.copyWith(
                  bottom: media.viewInsets.bottom + height,
                ),
              ),
              child: child,
            ),
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: height,
              // 画面（Navigator）の外に置くので、キーの説明（Tooltip）用に Overlay を持たせる
              child: Overlay(
                initialEntries: [
                  OverlayEntry(builder: (_) => const ScreenKeyboardPanel()),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}

class ScreenKeyboardPanel extends StatelessWidget {
  const ScreenKeyboardPanel({super.key});

  static const _alphabet = [
    ['1', '2', '3', '4', '5', '6', '7', '8', '9', '0'],
    ['q', 'w', 'e', 'r', 't', 'y', 'u', 'i', 'o', 'p'],
    ['a', 's', 'd', 'f', 'g', 'h', 'j', 'k', 'l', '-'],
    ['z', 'x', 'c', 'v', 'b', 'n', 'm', '.', '@', '_'],
  ];

  static const _symbols = [
    ['1', '2', '3', '4', '5', '6', '7', '8', '9', '0'],
    ['!', '?', '#', '\$', '%', '&', '*', '(', ')', '/'],
    ['+', '=', ':', ';', '\'', '"', ',', '<', '>', '\\'],
    ['[', ']', '{', '}', '~', '^', '|', '`', '¥', '・'],
  ];

  // 五十音（左から あ か さ た な は ま や ら わ）
  static const _kana = [
    ['あ', 'か', 'さ', 'た', 'な', 'は', 'ま', 'や', 'ら', 'わ'],
    ['い', 'き', 'し', 'ち', 'に', 'ひ', 'み', '「', 'り', 'を'],
    ['う', 'く', 'す', 'つ', 'ぬ', 'ふ', 'む', 'ゆ', 'る', 'ん'],
    ['え', 'け', 'せ', 'て', 'ね', 'へ', 'め', '」', 'れ', 'ー'],
    ['お', 'こ', 'そ', 'と', 'の', 'ほ', 'も', 'よ', 'ろ', '、'],
  ];

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: ScreenKeyboard.instance,
    builder: (context, _) => _build(context),
  );

  Widget _build(BuildContext context) {
    final keyboard = ScreenKeyboard.instance;
    final size = MediaQuery.sizeOf(context);
    final keyHeight = ScreenKeyboardHost.keyHeightFor(size);
    final target = keyboard.target;
    final kanaAllowed = target?.keyboardAllowsKana ?? true;
    final layout = keyboard.layout;

    Widget key(
      String label, {
      VoidCallback? onTap,
      Widget? child,
      int flex = 2,
      Color? color,
      Color? textColor,
      String? tooltip,
    }) {
      final button = Material(
        color: color ?? AppColors.surface,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(8),
          side: const BorderSide(color: AppColors.line),
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          // フォーカスを奪うと、入力先が変わってしまう
          canRequestFocus: false,
          onTap: onTap ?? () => keyboard.type(label),
          child: Center(
            child:
                child ??
                Text(
                  keyboard.shift && layout == ScreenKeyboardLayout.alphabet
                      ? label.toUpperCase()
                      : layout == ScreenKeyboardLayout.kana && keyboard.katakana
                      ? ScreenKeyboard.toKatakana(label)
                      : label,
                  style: TextStyle(
                    fontSize: keyHeight >= 54
                        ? 22
                        : keyHeight >= 44
                        ? 18
                        : 15,
                    color: textColor ?? AppColors.ink,
                  ),
                ),
          ),
        ),
      );
      return Expanded(
        flex: flex,
        child: Padding(
          padding: const EdgeInsets.all(2),
          child: SizedBox(
            height: keyHeight,
            child: tooltip == null
                ? button
                : Tooltip(message: tooltip, child: button),
          ),
        ),
      );
    }

    Widget row(List<String> keys) =>
        Row(children: [for (final k in keys) key(k)]);

    const special = Color(0xFFE6EAF1);
    final rows = switch (layout) {
      ScreenKeyboardLayout.alphabet => [for (final r in _alphabet) row(r)],
      ScreenKeyboardLayout.symbols => [for (final r in _symbols) row(r)],
      ScreenKeyboardLayout.kana => [for (final r in _kana) row(r)],
    };
    // 下の段は操作キー（かなは5段 + 1段、英字・記号は4段 + 1段）
    final bottom = Row(
      children: [
        if (layout == ScreenKeyboardLayout.alphabet)
          key(
            '',
            flex: 3,
            color: keyboard.shift ? AppColors.primarySoft : special,
            tooltip: '大文字',
            onTap: keyboard.toggleShift,
            child: Icon(
              keyboard.shift ? Icons.keyboard_capslock : Icons.arrow_upward,
            ),
          ),
        if (layout == ScreenKeyboardLayout.kana) ...[
          key('゛゜小', flex: 3, color: special, onTap: keyboard.modifyLast),
          key(
            'かな⇄カナ',
            flex: 3,
            color: keyboard.katakana ? AppColors.primarySoft : special,
            onTap: keyboard.toggleKatakana,
            child: Text(
              keyboard.katakana ? 'カナ→かな' : 'かな→カナ',
              style: const TextStyle(fontSize: 16),
            ),
          ),
          key('。', flex: 2, onTap: () => keyboard.type('。')),
        ],
        if (layout != ScreenKeyboardLayout.alphabet)
          key(
            'ABC',
            flex: 3,
            color: special,
            onTap: () => keyboard.setLayout(ScreenKeyboardLayout.alphabet),
          ),
        if (layout != ScreenKeyboardLayout.symbols)
          key(
            '記号',
            flex: 3,
            color: special,
            onTap: () => keyboard.setLayout(ScreenKeyboardLayout.symbols),
          ),
        if (kanaAllowed && layout != ScreenKeyboardLayout.kana)
          key(
            'かな',
            flex: 3,
            color: special,
            onTap: () => keyboard.setLayout(ScreenKeyboardLayout.kana),
          ),
        key(
          '空白',
          flex: layout == ScreenKeyboardLayout.kana ? 4 : 8,
          onTap: () =>
              keyboard.type(layout == ScreenKeyboardLayout.kana ? '　' : ' '),
        ),
        key(
          '',
          flex: 3,
          color: special,
          tooltip: '1文字消す',
          onTap: keyboard.backspace,
          child: const Icon(Icons.backspace_outlined),
        ),
        key(
          '決定',
          flex: 3,
          color: AppColors.primary,
          textColor: Colors.white,
          onTap: keyboard.submit,
          child: const Text(
            '決定',
            style: TextStyle(fontSize: 18, color: Colors.white),
          ),
        ),
        key(
          '',
          flex: 2,
          color: special,
          tooltip: 'キーボードを閉じる',
          onTap: keyboard.close,
          child: const Icon(Icons.keyboard_hide),
        ),
      ],
    );

    final content = Column(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [...rows, bottom],
    );
    return Material(
      color: AppColors.background,
      elevation: 8,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 8, 8, 8),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1100),
              child: content,
            ),
          ),
        ),
      ),
    );
  }
}
