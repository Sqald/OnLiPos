// OnLiPosOS のインストール画面（書き込む部分は差し替える）
import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onlipos/os/installer.dart';
import 'package:onlipos/os/installer_view.dart';
import 'package:onlipos/ui/app_theme.dart';
import 'package:onlipos/ui/status_footer.dart';

class _FakeBackend implements InstallerBackend {
  _FakeBackend({this.tpm = true, this.disks = _disks, this.events});

  static const _disks = [
    InstallDisk(
      path: '/dev/nvme0n1',
      bytes: 256060514304,
      model: 'Samsung SSD',
      transport: 'nvme',
    ),
    InstallDisk(
      path: '/dev/sda',
      bytes: 1000204886016,
      transport: 'sata',
      parts: [
        DiskPart(
          path: '/dev/sda1',
          bytes: 104857600,
          fstype: 'vfat',
          partLabel: 'EFI system partition',
        ),
        DiskPart(
          path: '/dev/sda2',
          bytes: 16777216,
          partLabel: 'Microsoft reserved partition',
        ),
        DiskPart(
          path: '/dev/sda3',
          bytes: 999000000000,
          fstype: 'BitLocker',
          label: 'C:',
        ),
      ],
    ),
  ];

  final bool tpm;
  final List<InstallDisk> disks;
  final List<InstallEvent>? events;
  List<String>? installedTo;

  @override
  Future<InstallerInfo> info() async => InstallerInfo(tpm: tpm, disks: disks);

  @override
  Stream<InstallEvent> run(List<String> disks) async* {
    installedTo = disks;
    for (final event
        in events ??
            const [
              InstallStep(1, 5, 'ディスクを準備しています'),
              InstallStep(3, 5, 'OnLiPosOS を書き込んでいます（数分かかります）'),
              InstallRecoveryKey(
                '123456-234567-345678-456789-567890-678901-789012-890123',
              ),
              InstallDone(),
            ]) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      yield event;
    }
  }
}

void main() {
  Future<void> pump(
    WidgetTester tester,
    _FakeBackend backend,
    Size size,
  ) async {
    InstallerBackend.instance = backend;
    addTearDown(
      () => InstallerBackend.instance = const ProcessInstallerBackend(),
    );
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        builder: withStatusFooter,
        home: const InstallerPage(),
      ),
    );
    await tester.pump();
  }

  Future<void> tapText(WidgetTester tester, String text) async {
    final finder = find.text(text).last;
    await tester.ensureVisible(finder);
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  for (final size in const [Size(1280, 800), Size(760, 400)]) {
    testWidgets('ディスクを選んで入れ、回復キーを控えてから再起動へ進む（$size）', (tester) async {
      final backend = _FakeBackend();
      await pump(tester, backend, size);
      expect(tester.takeException(), isNull);
      await tapText(tester, '始める');
      expect(find.text('SSD（NVMe）  256 GB'), findsOneWidget);
      expect(find.text('SSD / HDD（SATA）  1.0 TB'), findsOneWidget);
      expect(tester.takeException(), isNull);

      // ディスクを選ぶまでは書き込めない
      final write = find.widgetWithText(ElevatedButton, '消して書き込む');
      expect(tester.widget<ElevatedButton>(write).onPressed, isNull);
      await tapText(tester, 'SSD / HDD（SATA）  1.0 TB');
      await tapText(tester, '消して書き込む');
      // 確認で「消して書き込む」をもう一度押す
      await tapText(tester, '消して書き込む');
      await tester.pump(const Duration(milliseconds: 100));
      await tester.pumpAndSettle();
      expect(backend.installedTo, ['/dev/sda']);

      expect(find.text('回復キーを控えてください'), findsOneWidget);
      expect(
        find.text('123456-234567-345678-456789-567890-678901-789012-890123'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      final next = find.widgetWithText(ElevatedButton, '次へ');
      expect(tester.widget<ElevatedButton>(next).onPressed, isNull);
      await tapText(tester, '回復キーを控えました');
      await tapText(tester, '次へ');
      expect(find.text('インストールが終わりました'), findsWidgets);
      expect(find.text('再起動する'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('いまの中身を見せる（Windows が入っているディスクは赤字）', (tester) async {
    await pump(tester, _FakeBackend(), const Size(1280, 800));
    await tapText(tester, '始める');
    expect(find.text('いまの中身: 空（何も入っていません）'), findsOneWidget);
    expect(find.text('いまの中身: Windows（BitLocker で暗号化）・領域 3 個'), findsOneWidget);
    expect(find.text('・999 GB  BitLocker  「C:」'), findsOneWidget);
  });

  testWidgets('2台を選んでミラーで入れる', (tester) async {
    final backend = _FakeBackend();
    await pump(tester, backend, const Size(1280, 800));
    await tapText(tester, '始める');
    await tapText(tester, '2台のディスクでミラーにする');
    final write = find.widgetWithText(ElevatedButton, '消して書き込む');
    await tapText(tester, 'SSD（NVMe）  256 GB');
    // 1台だけではまだ書き込めない
    expect(tester.widget<ElevatedButton>(write).onPressed, isNull);
    await tapText(tester, 'SSD / HDD（SATA）  1.0 TB');
    expect(find.textContaining('（2台目）'), findsOneWidget);
    // 大きさが違うので、小さい方に合わせることを知らせる
    expect(find.textContaining('大きい方のディスクは 256 GB だけ使います'), findsOneWidget);
    await tapText(tester, '消して書き込む');
    expect(find.text('2台のディスクの中身をすべて消して書き込みますか？'), findsOneWidget);
    await tapText(tester, '消して書き込む');
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();
    expect(backend.installedTo, ['/dev/nvme0n1', '/dev/sda']);
  });

  testWidgets('TPM がなければ、暗号化しないことを知らせる', (tester) async {
    await pump(tester, _FakeBackend(tpm: false), const Size(1280, 800));
    await tapText(tester, '始める');
    expect(find.textContaining('暗号化せずに入れます'), findsOneWidget);
  });

  testWidgets('確認でやめると書き込まない', (tester) async {
    final backend = _FakeBackend();
    await pump(tester, backend, const Size(1280, 800));
    await tapText(tester, '始める');
    await tapText(tester, 'SSD（NVMe）  256 GB');
    await tapText(tester, '消して書き込む');
    await tapText(tester, 'やめる');
    expect(backend.installedTo, isNull);
  });

  testWidgets('失敗したら理由を出し、やり直せる', (tester) async {
    final backend = _FakeBackend(
      disks: const [InstallDisk(path: '/dev/sda', bytes: 64000000000)],
      events: const [
        InstallStep(1, 5, 'ディスクを準備しています'),
        InstallFailed('途中でエラーが起きました（mkfs.btrfs）'),
      ],
    );
    await pump(tester, backend, const Size(1280, 800));
    await tapText(tester, '始める');
    // ディスクが1つなら、最初から選んである
    await tapText(tester, '消して書き込む');
    await tapText(tester, '消して書き込む');
    await tester.pump(const Duration(milliseconds: 100));
    await tester.pumpAndSettle();
    expect(find.text('インストールできませんでした'), findsWidgets);
    expect(find.textContaining('mkfs.btrfs'), findsOneWidget);
    await tapText(tester, '最初からやり直す');
    expect(find.text('OnLiPosOS を入れるディスクを選んでください'), findsOneWidget);
  });

  testWidgets('書き込めるディスクがなければ知らせる', (tester) async {
    await pump(tester, _FakeBackend(disks: const []), const Size(1280, 800));
    await tapText(tester, '始める');
    expect(find.text('書き込めるディスクが見つかりません'), findsOneWidget);
  });

  test('インストーラーの出力を読む', () {
    final step = InstallEvent.parse('STEP 3/5 書き込んでいます') as InstallStep;
    expect([step.index, step.total, step.label], [3, 5, '書き込んでいます']);
    expect(
      (InstallEvent.parse('RECOVERY 111111-222222') as InstallRecoveryKey).key,
      '111111-222222',
    );
    expect(InstallEvent.parse('DONE'), isA<InstallDone>());
    expect(
      (InstallEvent.parse('ERROR だめでした') as InstallFailed).message,
      'だめでした',
    );
    expect(InstallEvent.parse('mkfs.ext4 1.47'), isNull);
    final info = InstallerInfo.fromJson({
      'tpm': true,
      'disks': [
        {
          'path': '/dev/sda',
          'bytes': 128035676160,
          'tran': 'sata',
          'model': 'X',
        },
      ],
    });
    expect(info.tpm, isTrue);
    expect(info.disks.single.sizeLabel, '128 GB');
  });
}
