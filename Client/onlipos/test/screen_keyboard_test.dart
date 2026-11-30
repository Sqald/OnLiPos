// 文字の入力欄（TextEntry）と、アプリの画面キーボード
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onlipos/ui/app_theme.dart';
import 'package:onlipos/ui/screen_keyboard.dart';
import 'package:onlipos/ui/text_entry.dart';

final platforms = TargetPlatformVariant({
  TargetPlatform.windows,
  TargetPlatform.android,
  TargetPlatform.linux,
});

void main() {
  late TextEditingController name, other;
  late List<String> submitted;

  setUp(() {
    ScreenKeyboard.instance.reset();
    name = TextEditingController();
    other = TextEditingController();
    submitted = [];
  });

  Future<void> pump(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        builder: (context, child) => ScreenKeyboardHost(child: child!),
        home: Scaffold(
          body: Column(
            children: [
              TextEntry(
                controller: name,
                decoration: const InputDecoration(labelText: '宛名'),
                onSubmitted: submitted.add,
              ),
              TextEntry(
                controller: other,
                decoration: const InputDecoration(labelText: 'ID'),
                allowKana: false,
                keyboardLayout: ScreenKeyboardLayout.alphabet,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> touch(WidgetTester tester, Finder finder) async {
    final gesture = await tester.startGesture(
      tester.getCenter(finder),
      kind: PointerDeviceKind.touch,
    );
    await gesture.up();
    await tester.pump();
  }

  Future<void> tapKey(WidgetTester tester, String label) async {
    await tester.tap(
      find.descendant(
        of: find.byType(ScreenKeyboardPanel),
        matching: find.text(label),
      ),
    );
    await tester.pump();
  }

  testWidgets('指で触れても、どのキーボードも出さない', (tester) async {
    await pump(tester);
    await touch(tester, find.widgetWithText(TextEntry, '宛名'));
    expect(find.byType(ScreenKeyboardPanel), findsNothing);
    // OS の文字入力につながないので、OS のタッチキーボードも出ない
    expect(tester.testTextInput.hasAnyClients, isFalse);
  }, variant: platforms);

  testWidgets('⌨ ボタンで出し、かなと「゛゜小」で入力して決定できる', (tester) async {
    await pump(tester);
    await touch(tester, find.byTooltip('画面のキーボードで入力').first);
    expect(find.byType(ScreenKeyboardPanel), findsOneWidget);
    expect(tester.testTextInput.hasAnyClients, isFalse);

    await tapKey(tester, 'か');
    await tapKey(tester, '゛゜小');
    await tapKey(tester, 'は');
    await tapKey(tester, '゛゜小');
    await tapKey(tester, '゛゜小');
    expect(name.text, 'がぱ');
    await tapKey(tester, 'かな→カナ');
    await tapKey(tester, 'ア');
    expect(name.text, 'がぱア');
    await tester.tap(find.byTooltip('1文字消す'));
    await tester.pump();
    expect(name.text, 'がぱ');

    await tapKey(tester, 'ABC');
    await tester.tap(find.byTooltip('大文字'));
    await tester.pump();
    await tapKey(tester, 'Q');
    await tapKey(tester, 'q');
    expect(name.text, 'がぱQq');

    await tapKey(tester, '決定');
    expect(submitted, ['がぱQq']);
    expect(find.byType(ScreenKeyboardPanel), findsNothing);
  }, variant: platforms);

  testWidgets('英数字だけの欄では、かなを出さない', (tester) async {
    await pump(tester);
    await touch(tester, find.byTooltip('画面のキーボードで入力').last);
    expect(find.byType(ScreenKeyboardPanel), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(ScreenKeyboardPanel),
        matching: find.text('かな'),
      ),
      findsNothing,
    );
    await tapKey(tester, '7');
    await tapKey(tester, 'x');
    expect(other.text, '7x');
  });

  testWidgets('キーボードが出ている間に別の欄に触れると、そちらに入力する', (tester) async {
    await pump(tester);
    await touch(tester, find.byTooltip('画面のキーボードで入力').first);
    await tapKey(tester, 'あ');
    await touch(tester, find.widgetWithText(TextEntry, 'ID'));
    expect(find.byType(ScreenKeyboardPanel), findsOneWidget);
    await tapKey(tester, '1');
    expect(name.text, 'あ');
    expect(other.text, '1');
  });

  testWidgets('触れたあとでも、つないだキーボードやバーコードで入力できる', (tester) async {
    await pump(tester);
    await touch(tester, find.widgetWithText(TextEntry, '宛名'));
    expect(tester.testTextInput.hasAnyClients, isFalse);
    // 最初の1文字はアプリが受け取り、そのあとは OS の文字入力（日本語入力など）に戻す
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.pump();
    expect(name.text, 'a');
    expect(tester.testTextInput.hasAnyClients, isTrue);
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'a1',
        selection: TextSelection.collapsed(offset: 2),
      ),
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(submitted, ['a1']);
  });

  testWidgets('画面のキーボードが出ている間に、つないだキーボードで打っても入る', (tester) async {
    await pump(tester);
    await touch(tester, find.byTooltip('画面のキーボードで入力').first);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(submitted, ['b']);
  });

  testWidgets('マウスで選んだときは、ふつうの入力欄（OS の日本語入力も使える）', (tester) async {
    await pump(tester);
    await tester.tap(
      find.widgetWithText(TextEntry, '宛名'),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    expect(tester.testTextInput.hasAnyClients, isTrue);
    await tester.enterText(find.widgetWithText(TextEntry, '宛名'), '上様');
    expect(name.text, '上様');
    expect(find.byType(ScreenKeyboardPanel), findsNothing);
  });

  test('「゛゜小」は 濁点 → 半濁点 → 小さい字 → もとの字 の順', () {
    expect(ScreenKeyboard.nextVariant('は'), 'ば');
    expect(ScreenKeyboard.nextVariant('ば'), 'ぱ');
    expect(ScreenKeyboard.nextVariant('ぱ'), 'は');
    expect(ScreenKeyboard.nextVariant('つ'), 'っ');
    expect(ScreenKeyboard.nextVariant('っ'), 'づ');
    expect(ScreenKeyboard.nextVariant('カ'), 'ガ');
    expect(ScreenKeyboard.nextVariant('ん'), isNull);
  });
}
