// 画面の下のフッター（OnLiPosOS の注意の表示）
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onlipos/os/onliposos.dart';
import 'package:onlipos/ui/app_session.dart';
import 'package:onlipos/ui/app_theme.dart';
import 'package:onlipos/ui/status_footer.dart';

void main() {
  tearDown(() {
    OnLiPosOS.runningOverride = null;
    OnLiPosOS.modeOverride = null;
    OnLiPosOS.usbWarningOverride = null;
  });

  for (final width in const [1280.0, 760.0]) {
    testWidgets('USB メモリの注意を出しても、はみ出さず押すと理由が出る（幅 $width）', (tester) async {
      OnLiPosOS.runningOverride = true;
      OnLiPosOS.modeOverride = 'live';
      OnLiPosOS.usbWarningOverride = 'USB メモリがハブの先につながっています（1-2.4）。';
      AppSession.instance
        ..pendingCount = 3
        ..failedCount = 1;
      addTearDown(() {
        AppSession.instance
          ..pendingCount = 0
          ..failedCount = 0;
      });
      tester.view.physicalSize = Size(width, 600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          builder: withStatusFooter,
          home: const Scaffold(body: SizedBox.expand()),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      // 狭い画面では短く出す
      final label = width >= 1100 ? 'USB メモリは本体に直接挿してください' : 'USB 注意';
      expect(find.text(label), findsOneWidget);
      await tester.tap(find.text(label));
      await tester.pump();
      expect(find.textContaining('ハブの先につながっています'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 5));
    });
  }
}
