import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onlipos/os/onliposos.dart';
import 'package:onlipos/ui/licenses.dart';

void main() {
  tearDown(() => OnLiPosOS.runningOverride = null);

  testWidgets('ライセンス一覧に OnLiPos と OnLiPosOS が出る', (tester) async {
    OnLiPosOS.runningOverride = true;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showAppLicenses(context),
            child: const Text('open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.text('OnLiPos'), findsWidgets);
    expect(find.text('OnLiPosOS'), findsOneWidget);
  });
}
