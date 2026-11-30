// 番号・金額の入力（テンキー・つないだキーボード・バーコードリーダー）。
// Windows と Android の両方の動きで確認する（Windows は、入力欄の外を押すと選択が外れる）。
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onlipos/cash/denomination_form.dart';
import 'package:onlipos/ui/amount_dialog.dart';
import 'package:onlipos/ui/app_theme.dart';
import 'package:onlipos/ui/credential_pad.dart';
import 'package:onlipos/ui/ime_control.dart';
import 'package:onlipos/ui/key_field.dart';
import 'package:onlipos/ui/num_pad.dart';
import 'package:onlipos/ui/pad_field.dart';
import 'package:onlipos/ui/scanner_buffer.dart';
import 'package:onlipos/ui/screen_keyboard.dart';

import 'support/input.dart';

final platforms = TargetPlatformVariant({
  TargetPlatform.windows,
  TargetPlatform.android,
  TargetPlatform.linux,
});

Widget app(Widget child) => MaterialApp(
  theme: buildAppTheme(),
  builder: (context, child) => ScreenKeyboardHost(child: child!),
  home: Scaffold(body: SingleChildScrollView(child: child)),
);

void main() {
  late TextEditingController code, pin;
  var submitted = 0;
  setUp(() {
    ScreenKeyboard.instance.reset();
    code = TextEditingController();
    pin = TextEditingController();
    submitted = 0;
  });

  Future<void> pumpPad(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      app(
        CredentialPad(
          codeController: code,
          pinController: pin,
          onSubmit: () => submitted++,
        ),
      ),
    );
    await tester.pump();
  }

  for (final kind in [PointerDeviceKind.touch, PointerDeviceKind.mouse]) {
    testWidgets('番号とPINをテンキーで入力できる（${kind.name}）', (tester) async {
      await pumpPad(tester);
      await tapPad(tester, '1001', kind: kind);
      await tester.tap(keyField('PIN（暗証番号）'), kind: kind);
      await tester.pump();
      await tapPad(tester, '1234', kind: kind);
      expect((code.text, pin.text), ('1001', '1234'));
      expect(tester.testTextInput.hasAnyClients, isFalse);
      await tester.tap(find.text('確認'), kind: kind);
      expect(submitted, 1);
    }, variant: platforms);
  }

  testWidgets('テンキーと決定だけで、番号からPINへ進める', (tester) async {
    await pumpPad(tester);
    await tapPad(tester, '1001');
    await tester.tap(find.text('確認'));
    await tester.pump();
    expect(submitted, 0);
    await tapPad(tester, '1234');
    expect((code.text, pin.text), ('1001', '1234'));
    await tester.tap(find.text('確認'));
    expect(submitted, 1);
  }, variant: platforms);

  testWidgets('つないだキーボードだけで入力できる（Enter で進む）', (tester) async {
    await pumpPad(tester);
    await typeKeys(tester, '1001');
    await pressEnter(tester);
    await typeKeys(tester, '1234');
    await pressEnter(tester);
    expect((code.text, pin.text, submitted), ('1001', '1234', 1));
  }, variant: platforms);

  testWidgets('番号を選び直して直せる・1文字消す・クリア', (tester) async {
    await pumpPad(tester);
    await tapPad(tester, '1009');
    await tester.tap(find.text('確認'));
    await tester.pump();
    await tapPad(tester, '12');
    await tester.tap(keyField('従業員番号'));
    await tester.pump();
    await tester.tap(find.byIcon(Icons.backspace_outlined));
    await tapPad(tester, '1');
    expect((code.text, pin.text), ('1001', '12'));
    await tester.tap(find.text('クリア'));
    await tester.pump();
    expect((code.text, pin.text), ('', '12'));
  }, variant: platforms);

  testWidgets('PINを間違えて消えたときは、続けてPINに入力できる', (tester) async {
    await pumpPad(tester);
    await tapPad(tester, '1001');
    await tester.tap(find.text('確認'));
    await tester.pump();
    await tapPad(tester, '9999');
    pin.clear();
    await tester.pump();
    await tapPad(tester, '1234');
    expect((code.text, pin.text), ('1001', '1234'));
  }, variant: platforms);

  testWidgets('打刻のあと両方が消えたら、次の人の番号から入力できる', (tester) async {
    await pumpPad(tester);
    await tapPad(tester, '1001');
    await tester.tap(find.text('確認'));
    await tester.pump();
    await tapPad(tester, '1234');
    pin.clear();
    code.clear();
    await tester.pump();
    await tapPad(tester, '1002');
    expect((code.text, pin.text), ('1002', ''));
  }, variant: platforms);

  testWidgets('PINは6桁まで・数字だけ、番号は英字も使える', (tester) async {
    await pumpPad(tester);
    await typeKeys(tester, 'a１２');
    expect(code.text, 'a12');
    await pressEnter(tester);
    await typeKeys(tester, '12x345678');
    expect(pin.text, '123456');
    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    expect(pin.text, '12345');
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    expect(pin.text, '');
  });

  testWidgets('PINの文字は画面にも読み上げにも出さない', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpPad(tester);
    pin.text = '1234';
    await tester.pump();
    expect(find.textContaining('1234'), findsNothing);
    expect(find.bySemanticsLabel(RegExp('1234')), findsNothing);
    expect(find.text('●●●●'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('番号の欄は、OSから文字入力欄に見えない', (tester) async {
    final semantics = tester.ensureSemantics();
    await pumpPad(tester);
    await tester.tap(keyField('従業員番号'));
    await tester.pump();
    expect(find.byType(EditableText), findsNothing);
    expect(
      tester.getSemantics(keyField('PIN（暗証番号）')).flagsCollection.isTextField,
      isFalse,
    );
    semantics.dispose();
  });

  testWidgets('ボタンを押したときだけ、画面のキーボードで入力できる', (tester) async {
    await pumpPad(tester);
    await typeKeys(tester, '1');
    expect(find.byType(ScreenKeyboardPanel), findsNothing);
    await tester.tap(find.byTooltip('画面のキーボードで入力'));
    await tester.pump();
    // アプリの画面キーボード。OS の文字入力（タッチキーボード）は使わない
    expect(find.byType(ScreenKeyboardPanel), findsOneWidget);
    expect(tester.testTextInput.hasAnyClients, isFalse);
    // 番号の欄では、かなは出さない
    expect(find.text('かな'), findsNothing);
    for (final key in ['a', 'b', 'c']) {
      await tester.tap(find.text(key));
      await tester.pump();
    }
    expect(code.text, '1abc');
    await tester.tap(find.byTooltip('キーボードを閉じる'));
    await tester.pump();
    expect(find.byType(ScreenKeyboardPanel), findsNothing);
    await typeKeys(tester, '1');
    expect(code.text, '1abc1');
  }, variant: platforms);

  testWidgets('番号の欄で画面のキーボードを使っても、日本語入力は有効にしない', (tester) async {
    await pumpPad(tester);
    await tester.tap(find.byTooltip('画面のキーボードで入力'));
    await tester.pump();
    expect(ImeControl.isEditingText, isFalse);
  });

  group('金額のダイアログ', () {
    Future<Future<int?>> open(WidgetTester tester) async {
      late Future<int?> result;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () => result = showAmountDialog(
                  context,
                  title: 'カード',
                  initial: 4120,
                  max: 4120,
                ),
                child: const Text('開く'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('開く'));
      await tester.pumpAndSettle();
      return result;
    }

    testWidgets('最初の金額は、打ち始めると置き換わる', (tester) async {
      final result = await open(tester);
      await tapPad(tester, '1');
      await tester.tap(find.text('00'));
      await tester.pump();
      await tapPad(tester, '0');
      expect(tester.testTextInput.hasAnyClients, isFalse);
      await tester.tap(find.text('決定'));
      await tester.pumpAndSettle();
      expect(await result, 1000);
    }, variant: platforms);

    testWidgets('上限を超えたら理由を出し、打ち直せる', (tester) async {
      final result = await open(tester);
      await typeKeys(tester, '0099999');
      await pressEnter(tester);
      expect(find.text('¥4,120 以下で入力してください'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.delete);
      await typeKeys(tester, '500');
      await pressEnter(tester);
      await tester.pumpAndSettle();
      expect(await result, 500);
    });

    testWidgets('何も入れずに決定すると、最初の金額になる', (tester) async {
      final result = await open(tester);
      await pressEnter(tester);
      await tester.pumpAndSettle();
      expect(await result, 4120);
    });

    testWidgets('Esc でやめられる', (tester) async {
      final result = await open(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(await result, isNull);
    });
  });

  group('金種の入力', () {
    Future<Map<int, TextEditingController>> open(
      WidgetTester tester,
      Size size,
    ) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final controllers = {
        for (final d in [10000, 5000, 1000]) d: TextEditingController(),
      };
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: DenominationForm(
              controllers: controllers,
              totalLabel: '合計',
              total: 0,
              submitLabel: '登録',
              onSubmit: () {},
            ),
          ),
        ),
      );
      await tester.pump();
      return controllers;
    }

    testWidgets('テンキーと「次の金種へ」で順に入力できる', (tester) async {
      final c = await open(tester, const Size(1280, 800));
      await tapPad(tester, '3', kind: PointerDeviceKind.mouse);
      await tester.tap(find.text('次の金種へ'), kind: PointerDeviceKind.mouse);
      await tester.pump();
      await tapPad(tester, '05', kind: PointerDeviceKind.mouse);
      expect((c[10000]!.text, c[5000]!.text), ('3', '05'));
      await pressEnter(tester);
      await typeKeys(tester, '12');
      expect(c[1000]!.text, '12');
      expect(tester.testTextInput.hasAnyClients, isFalse);
    }, variant: platforms);

    testWidgets('狭い画面では、触れるとテンキーが開く', (tester) async {
      final c = await open(tester, const Size(600, 900));
      await tester.tap(find.byType(KeyField).at(1));
      await tester.pumpAndSettle();
      await tapPad(tester, '7');
      await tester.tap(find.text('決定'));
      await tester.pumpAndSettle();
      expect(c[5000]!.text, '7');
    }, variant: platforms);
  });

  testWidgets('数量の欄は、指で触れるとテンキー、マウスではそのまま入力', (tester) async {
    final c = TextEditingController(text: '1');
    await tester.pumpWidget(app(PadField(controller: c, title: '数量')));
    await tester.tap(find.byType(PadField), kind: PointerDeviceKind.mouse);
    await tester.pumpAndSettle();
    expect(find.byType(NumPad), findsNothing);
    await typeKeys(tester, '2');
    expect(c.text, '12');
    await tester.tap(find.byType(PadField));
    await tester.pumpAndSettle();
    await tapPad(tester, '30');
    await tester.tap(find.text('決定'));
    await tester.pumpAndSettle();
    expect(c.text, '30');
  }, variant: platforms);

  testWidgets('貼り付けられる（数字だけの欄では数字だけ）', (tester) async {
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async =>
          call.method == 'Clipboard.getData' ? {'text': ' shop-1 23\n'} : null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final any = TextEditingController(), digits = TextEditingController();
    await tester.pumpWidget(
      app(
        Column(
          children: [
            KeyField(controller: any, digitsOnly: false),
            KeyField(controller: digits),
          ],
        ),
      ),
    );
    for (var i = 0; i < 2; i++) {
      await tester.tap(find.byType(KeyField).at(i));
      await tester.pump();
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
    }
    expect((any.text, digits.text), ('shop-123', '123'));
  });

  group('バーコードリーダー', () {
    Future<(List<String>, void Function(Duration))> open(
      WidgetTester tester,
    ) async {
      final codes = <String>[];
      var now = DateTime(2026);
      final buffer = ScannerBuffer(codes.add, now: () => now);
      await tester.pumpWidget(
        MaterialApp(
          home: Focus(
            autofocus: true,
            onKeyEvent: (_, e) => buffer.handle(e),
            child: const SizedBox(),
          ),
        ),
      );
      await tester.pump();
      return (codes, (Duration d) => now = now.add(d));
    }

    testWidgets('Enter・テンキーの Enter・Tab で区切る', (tester) async {
      final (codes, _) = await open(tester);
      for (final end in [
        LogicalKeyboardKey.enter,
        LogicalKeyboardKey.numpadEnter,
        LogicalKeyboardKey.tab,
      ]) {
        await typeKeys(tester, '4901234567894');
        await tester.sendKeyEvent(end);
      }
      expect(codes, List.filled(3, '4901234567894'));
    });

    testWidgets('誤って押したキーが、次の読み取りに混ざらない', (tester) async {
      final (codes, wait) = await open(tester);
      await typeKeys(tester, '9');
      wait(const Duration(seconds: 4));
      await typeKeys(tester, '4901234567894');
      await pressEnter(tester);
      expect(codes, ['4901234567894']);
    });

    testWidgets('空の Enter・Ctrl との組み合わせ・制御文字は無視する', (tester) async {
      final (codes, _) = await open(tester);
      await pressEnter(tester);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyC, character: 'c');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.backspace, character: '\b');
      await typeKeys(tester, 'SET01');
      await pressEnter(tester);
      expect(codes, ['SET01']);
    });

    testWidgets('全角で届いても半角にする', (tester) async {
      final (codes, _) = await open(tester);
      await typeKeys(tester, '４９０');
      await pressEnter(tester);
      expect(codes, ['490']);
    });
  });
}
