// 画面のテストで、番号の入力欄（KeyField）を操作する
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onlipos/ui/key_field.dart';
import 'package:onlipos/ui/num_pad.dart';

Finder keyField(String label) => find.byWidgetPredicate(
  (w) =>
      w is KeyField &&
      (w.decoration.labelText == label || w.decoration.hintText == label),
  description: 'KeyField($label)',
);

/// つないだキーボード・バーコードリーダーからの入力
Future<void> typeKeys(WidgetTester tester, String text) async {
  for (final c in text.split('')) {
    final key = LogicalKeyboardKey.findKeyByKeyId(c.codeUnitAt(0));
    await tester.sendKeyEvent(
      RegExp('[0-9a-z]').hasMatch(c) && key != null
          ? key
          : LogicalKeyboardKey.space,
      character: c,
    );
  }
  await tester.pump();
}

Future<void> typeInto(WidgetTester tester, Finder field, String text) async {
  await tester.tap(field, kind: PointerDeviceKind.mouse);
  await tester.pump();
  tester.widget<KeyField>(field).controller.clear();
  await typeKeys(tester, text);
}

Future<void> pressEnter(WidgetTester tester) async {
  await tester.sendKeyEvent(LogicalKeyboardKey.enter);
  await tester.pump();
}

/// 画面のテンキーを押す
Future<void> tapPad(
  WidgetTester tester,
  String digits, {
  PointerDeviceKind kind = PointerDeviceKind.touch,
}) async {
  for (final d in digits.split('')) {
    await tester.tap(
      find.descendant(of: find.byType(NumPad), matching: find.text(d)).last,
      kind: kind,
    );
    await tester.pump();
  }
}
