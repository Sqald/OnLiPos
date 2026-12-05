// Client だけの更新（署名の確認・取り込み・戻す）と、その画面。
// 実物の .deb と、OS/update の署名用スクリプト（openssl）を使うので、dpkg-deb と openssl が無い環境では飛ばす
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onlipos/os/onliposos.dart';
import 'package:onlipos/os/update/client_updater.dart';
import 'package:onlipos/os/update/update_manifest.dart';
import 'package:onlipos/os/update/update_view.dart';
import 'package:onlipos/ui/app_theme.dart';
import 'package:onlipos/ui/status_footer.dart';

bool _has(String command) => Process.runSync('which', [command]).exitCode == 0;

final _tools = _has('dpkg-deb') && _has('openssl');
const _scripts = '../../OS/update';

late Directory _work;
late String _key;
late String _pub;

/// 取り込まれる側の .deb（/opt/onlipos/onlipos を持つ）
File _deb(String version) {
  final tree = Directory('${_work.path}/tree-$version')
    ..createSync(recursive: true);
  Directory('${tree.path}/opt/onlipos/lib').createSync(recursive: true);
  final exe = File('${tree.path}/opt/onlipos/onlipos')
    ..writeAsStringSync('#!/bin/sh\necho $version\n');
  Process.runSync('chmod', ['755', exe.path]);
  Directory('${tree.path}/DEBIAN').createSync();
  File('${tree.path}/DEBIAN/control').writeAsStringSync(
    'Package: onlipos-client\nVersion: $version\nArchitecture: amd64\n'
    'Maintainer: t <t@example.com>\nDescription: t\n',
  );
  final deb = File('${_work.path}/c-$version.deb');
  final r = Process.runSync('dpkg-deb', [
    '--root-owner-group',
    '--build',
    tree.path,
    deb.path,
  ]);
  expect(r.exitCode, 0, reason: '${r.stderr}');
  return deb;
}

/// OS/update/make-manifest.sh（リリースの CI と同じもの）で案内を作って署名する
Map<String, List<int>> _publish(File deb, String version, {String? minOs}) {
  final out =
      '${_work.path}/m-$version-${DateTime.now().microsecondsSinceEpoch}';
  final r = Process.runSync('bash', [
    '$_scripts/make-manifest.sh',
    '--out',
    out,
    '--key',
    _key,
    '--client-deb',
    deb.path,
    '--client-version',
    version,
    '--client-url',
    'https://example.com/c-$version.deb',
    if (minOs != null) ...['--min-os', minOs],
    '--notes',
    '更新$version',
  ]);
  expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
  return {
    'm': File('$out/update-manifest.json').readAsBytesSync(),
    's': File('$out/update-manifest.json.sig').readAsBytesSync(),
    'd': deb.readAsBytesSync(),
  };
}

ClientUpdater _updater(
  Map<String, List<int>> served,
  Directory app, {
  String current = '1.3.3',
  String os = '1.0.0',
  String? publicKey,
}) {
  final client = MockClient.streaming((req, _) async {
    final path = req.url.path;
    final body = path.endsWith('update-manifest.json')
        ? served['m']
        : path.endsWith('update-manifest.json.sig')
        ? served['s']
        : path.endsWith('.deb')
        ? served['d']
        : null;
    if (body == null) return http.StreamedResponse(Stream.value([]), 404);
    final half = body.length ~/ 2;
    return http.StreamedResponse(
      Stream.fromIterable([body.sublist(0, half), body.sublist(half)]),
      200,
    );
  });
  return ClientUpdater(
    currentVersion: current,
    osVersion: os,
    httpClient: client,
    appDir: app,
    publicKey: publicKey ?? _pub,
    manifestUrl: Uri.parse('https://example.com/update-manifest.json'),
  );
}

Directory _app(String name) => Directory('${_work.path}/$name');

Matcher _rejects(String text) => throwsA(
  isA<UpdateException>().having((e) => e.message, 'message', contains(text)),
);

void main() {
  setUpAll(() {
    if (!_tools) return;
    _work = Directory.systemTemp.createTempSync('onlipos-update-test');
    _key = '${_work.path}/key.pem';
    Process.runSync('openssl', [
      'genpkey',
      '-algorithm',
      'ed25519',
      '-out',
      _key,
    ]);
    final der = Process.runSync('bash', [
      '-c',
      "openssl pkey -in $_key -pubout -outform DER | tail -c 32 | base64 -w0",
    ]);
    _pub = '${der.stdout}'.trim();
  });
  tearDownAll(() {
    if (_tools) _work.deleteSync(recursive: true);
  });

  final skip = _tools ? null : 'dpkg-deb と openssl が必要';

  test('版を数字として比べる', () {
    expect(compareVersions('1.3.10', '1.3.9'), 1);
    expect(compareVersions('1.3.3+10', '1.3.3'), 0);
    expect(compareVersions('1.4', '1.3.9'), 1);
    expect(compareVersions('1.2.9', '1.3.3'), -1);
  });

  test('署名の鍵は、リポジトリの公開鍵のファイルと同じ', () {
    final file = File('$_scripts/update-public-key.txt');
    expect(file.existsSync(), isTrue);
    expect(UpdateKeys.official, file.readAsStringSync().trim());
  });

  group('取り込み', () {
    test('openssl で署名した案内を読み、取り込んで切り替え、戻せる', () async {
      final app = _app('flow');
      final s134 = _publish(_deb('1.3.4'), '1.3.4', minOs: '1.0.0');
      var u = _updater(s134, app);
      var check = await u.check();
      expect(check.status, UpdateStatus.available);
      expect(check.asset!.version, '1.3.4');

      var received = 0;
      await u.install(check, onProgress: (r, t) => received = r);
      expect(received, check.asset!.size);
      expect(u.installedVersion, '1.3.4');
      expect(
        File('${app.path}/current/VERSION').readAsStringSync().trim(),
        '1.3.4',
      );
      expect(
        Process.runSync(
          '${app.path}/current/onlipos',
          [],
        ).stdout.toString().trim(),
        '1.3.4',
        reason: '実行の権限が残る',
      );
      expect(Directory('${app.path}/tmp').existsSync(), isFalse);

      // 再起動前でも、取り込み済みの版は新しい更新ではない
      check = await _updater(s134, app).check();
      expect(check.status, UpdateStatus.upToDate);

      // 次の版・その次の版（古い版は消え、前の 1 つだけ残る）
      await Future<void>.delayed(const Duration(seconds: 1));
      final s135 = _publish(_deb('1.3.5'), '1.3.5');
      u = _updater(s135, app, current: '1.3.4');
      await u.install(await u.check());
      expect(u.installedVersion, '1.3.5');
      expect(u.previousVersion, '1.3.4');
      await Future<void>.delayed(const Duration(seconds: 1));
      final s136 = _publish(_deb('1.3.6'), '1.3.6');
      u = _updater(s136, app, current: '1.3.5');
      await u.install(await u.check());
      expect(Directory('${app.path}/versions/1.3.4').existsSync(), isFalse);
      expect(Directory('${app.path}/versions/1.3.5').existsSync(), isTrue);

      // 戻す（入れ替わる）→ もう一度で元に戻る
      await u.rollback();
      expect([u.installedVersion, u.previousVersion], ['1.3.5', '1.3.6']);
      await u.rollback();
      expect(u.installedVersion, '1.3.6');
    }, skip: skip);

    test('前の版がなければ、OS に入っている版に戻す（current を消す）', () async {
      final app = _app('bare');
      final s = _publish(_deb('1.3.4'), '1.3.4');
      final u = _updater(s, app);
      await u.install(await u.check());
      await u.rollback();
      expect(u.installedVersion, isNull);
      await expectLater(u.rollback(), throwsA(isA<UpdateException>()));
    }, skip: skip);

    test('署名の合わない案内・鍵が未設定・書き換えた案内は取り込まない', () async {
      final s = _publish(_deb('1.3.4'), '1.3.4');
      await expectLater(
        _updater(
          s,
          _app('k1'),
          publicKey: base64Encode(List.filled(32, 7)),
        ).check(),
        _rejects('署名'),
      );
      await expectLater(
        _updater(s, _app('k2'), publicKey: '').check(),
        _rejects('鍵'),
      );
      final tampered = Map<String, List<int>>.from(
        s,
      )..['m'] = utf8.encode(utf8.decode(s['m']!).replaceAll('1.3.4', '9.9.9'));
      await expectLater(_updater(tampered, _app('k3')).check(), _rejects('署名'));
    }, skip: skip);

    test('ファイルが案内と違う（書き換え・大きすぎる）なら何も置かない', () async {
      final s = _publish(_deb('1.3.4'), '1.3.4');
      final changed = Map<String, List<int>>.from(s)
        ..['d'] = [...s['d']!.sublist(0, s['d']!.length - 1), 0];
      var u = _updater(changed, _app('d1'));
      var check = await u.check();
      await expectLater(u.install(check), _rejects('案内と合いません'));
      expect(u.installedVersion, isNull);
      expect(Directory('${_app('d1').path}/tmp').existsSync(), isFalse);

      final bigger = Map<String, List<int>>.from(s)
        ..['d'] = [...s['d']!, 1, 2, 3];
      u = _updater(bigger, _app('d2'));
      check = await u.check();
      await expectLater(u.install(check), _rejects('大きい'));
    }, skip: skip);

    test('古い案内の使い回しと、OS が古いときの更新は取り込まない', () async {
      final deb = _deb('1.3.4');
      final old = _publish(deb, '1.3.4');
      await Future<void>.delayed(const Duration(seconds: 1));
      final newer = _publish(_deb('1.3.5'), '1.3.5');
      final app = _app('replay');
      await _updater(newer, app).check();
      await expectLater(_updater(old, app).check(), _rejects('古い'));

      final needs = _publish(_deb('1.3.6'), '1.3.6', minOs: '1.2.0');
      final u = _updater(needs, _app('os'), os: '1.0.0');
      final check = await u.check();
      expect(check.status, UpdateStatus.needsNewerOs);
      await expectLater(u.install(check), throwsA(isA<UpdateException>()));
    }, skip: skip);
  });

  group('画面', () {
    late _FakeUpdater fake;
    var restarted = 0;

    setUp(() {
      fake = _FakeUpdater();
      restarted = 0;
      OnLiPosOS.runningOverride = true;
      OnLiPosOS.modeOverride = 'installed';
      UpdateView.updaterFactory = () => fake;
      UpdateView.restart = () => restarted++;
    });
    tearDown(() {
      OnLiPosOS.runningOverride = null;
      OnLiPosOS.modeOverride = null;
    });

    Future<void> open(WidgetTester tester, Size size) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          builder: withStatusFooter,
          home: const UpdateView(),
        ),
      );
      await tester.pump();
    }

    testWidgets('小さい画面でもはみ出さない', (tester) async {
      fake.current = '1.9.0';
      fake.previous = '1.8.0';
      fake.bad = ['1.9.1'];
      await open(tester, const Size(760, 400));
      expect(tester.takeException(), isNull);
      await tester.scrollUntilVisible(find.text('前の版に戻す'), 100);
      expect(tester.takeException(), isNull);
    });

    for (final size in const [Size(1280, 800), Size(1024, 600)]) {
      testWidgets('更新を確認して、更新し、立ち上げ直す（$size）', (tester) async {
        await open(tester, size);
        await tester.scrollUntilVisible(find.text('更新を確認する'), 100);
        await tester.tap(find.text('更新を確認する'));
        await tester.pumpAndSettle();
        await tester.scrollUntilVisible(find.text('ダウンロードして更新'), 100);
        expect(find.textContaining('新しい版 1.9.0 があります'), findsOneWidget);
        await tester.tap(find.text('ダウンロードして更新'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('更新する'));
        await tester.pumpAndSettle();
        expect(fake.installed, ['1.9.0']);
        expect(find.text('立ち上げ直します'), findsOneWidget);
        await tester.tap(find.text('OK'));
        await tester.pumpAndSettle();
        expect(restarted, 1);
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('署名が合わないなどの失敗は理由を出し、何も変えない', (tester) async {
      fake.failure = const UpdateException('更新の案内の署名が正しくありません。取り込みません');
      await open(tester, const Size(1280, 800));
      await tester.tap(find.text('更新を確認する'));
      await tester.pumpAndSettle();
      expect(find.textContaining('署名が正しくありません'), findsOneWidget);
      expect(fake.installed, isEmpty);
    });

    testWidgets('取り込み済みなら「戻す」を出し、確認して戻す', (tester) async {
      fake.current = '1.9.0';
      fake.previous = '1.8.0';
      await open(tester, const Size(1280, 800));
      await tester.scrollUntilVisible(find.text('前の版に戻す'), 100);
      await tester.tap(find.text('前の版に戻す'));
      await tester.pumpAndSettle();
      expect(find.text('1.8.0 に戻しますか？'), findsOneWidget);
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('戻す'),
        ),
      );
      await tester.pumpAndSettle();
      expect(fake.rolledBack, 1);
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(restarted, 1);
    });

    testWidgets('お試し起動（保存なし）では更新できないと伝える', (tester) async {
      OnLiPosOS.modeOverride = 'live';
      await open(tester, const Size(1280, 800));
      expect(find.text('更新できません'), findsOneWidget);
      expect(find.text('更新を確認する'), findsNothing);
    });

    testWidgets('起動に失敗して使わなくなった版を知らせる', (tester) async {
      fake.bad = ['1.9.0'];
      await open(tester, const Size(1280, 800));
      expect(find.text('使わない版（起動に失敗）'), findsOneWidget);
    });
  });
}

/// ネットワークも .deb も使わず、画面の動きだけを確かめるための更新係
class _FakeUpdater extends ClientUpdater {
  _FakeUpdater() : super(currentVersion: '1.3.3', osVersion: '1.0.0');

  String? current;
  String? previous;
  List<String> bad = [];
  UpdateException? failure;
  final installed = <String>[];
  int rolledBack = 0;

  @override
  String? get installedVersion => current;
  @override
  String? get previousVersion => previous;
  @override
  List<String> get badVersions => bad;

  static final _asset = ReleaseAsset(
    version: '1.9.0',
    url: Uri.parse('https://example.com/c.deb'),
    sha256: 'a' * 64,
    size: 40 * 1024 * 1024,
    notes: '会計の速度を改善',
  );

  @override
  Future<UpdateCheck> check() async {
    if (failure != null) throw failure!;
    return UpdateCheck(
      UpdateStatus.available,
      UpdateManifest(
        issuedAt: DateTime.utc(2026, 12, 5),
        channel: 'stable',
        client: _asset,
      ),
      _asset,
    );
  }

  @override
  Future<void> install(
    UpdateCheck check, {
    void Function(int received, int total)? onProgress,
  }) async {
    installed.add(check.asset!.version);
    onProgress?.call(1, 1);
  }

  @override
  Future<void> rollback() async => rolledBack++;
}
