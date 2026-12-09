// Client だけの更新（署名の確認・取り込み・戻す）と、その画面。
// 実物の .deb と、OS/update の署名用スクリプト（openssl）を使うので、dpkg-deb と openssl が無い環境では飛ばす
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onlipos/os/onliposos.dart';
import 'package:onlipos/os/update/client_updater.dart';
import 'package:onlipos/os/update/os_updater.dart';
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
    'Package: onlipos-client\nVersion: $version\nArchitecture: ${hostArchitecture()}\n'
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
Map<String, List<int>> _publish(
  File deb,
  String version, {
  String? minOs,
  bool arm64 = false,
}) {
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
    if (arm64) ...[
      '--client-arm64-deb',
      deb.path,
      '--client-arm64-url',
      'https://example.com/c-$version-arm64.deb',
    ],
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
  String? architecture,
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
    architecture: architecture,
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

    test('CPU に合う Client だけを取り込む（arm64 の端末は amd64 の .deb を使わない）', () async {
      // amd64 の .deb を、amd64 用と arm64 用の両方として配った案内
      final served = _publish(_deb('1.3.4'), '1.3.4', arm64: true);
      final arm = _updater(served, _app('arm'), architecture: 'arm64');
      final check = await arm.check();
      expect(check.status, UpdateStatus.available);
      expect(check.asset!.url.path, endsWith('-arm64.deb'));
      // 中の .deb の CPU が違えば（ここでは amd64 の .deb を arm64 の端末へ）取り込まない
      if (hostArchitecture() != 'arm64') {
        await expectLater(arm.install(check), _rejects('この端末'));
      }

      // amd64 用だけの案内: arm64 の端末には更新なし
      final onlyAmd = _publish(_deb('1.3.5'), '1.3.5');
      final none = await _updater(
        onlyAmd,
        _app('arm2'),
        architecture: 'arm64',
      ).check();
      expect(none.status, UpdateStatus.upToDate);
      expect(none.asset, isNull);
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

  group('OS の更新（取り込み）', () {
    /// OS の更新の一式（中身は何でもよい。Client は SHA-256 を確かめて root のスクリプトへ渡すだけ）
    Map<String, List<int>> osServed() {
      final bundle = File(
        '${_work.path}/os-bundle-${DateTime.now().microsecondsSinceEpoch}.tar.zst',
      )..writeAsBytesSync(List.generate(5000, (i) => i % 251));
      final out = '${_work.path}/om-${DateTime.now().microsecondsSinceEpoch}';
      final r = Process.runSync('bash', [
        '$_scripts/make-manifest.sh',
        '--out',
        out,
        '--key',
        _key,
        '--os-bundle',
        bundle.path,
        '--os-version',
        '1.1.0',
        '--os-url',
        'https://example.com/os.tar.zst',
        '--os-notes',
        '起動の設定を改善',
      ]);
      expect(r.exitCode, 0, reason: '${r.stdout}${r.stderr}');
      return {
        'm': File('$out/update-manifest.json').readAsBytesSync(),
        's': File('$out/update-manifest.json.sig').readAsBytesSync(),
        'bundle': bundle.readAsBytesSync(),
        'sig': utf8.encode('c2ln'), // 署名の中身は root 側が確かめる
      };
    }

    OsUpdater osUpdater(
      Map<String, List<int>> served,
      Directory dir,
      Runner run, {
      String current = '1.0.0',
    }) {
      final client = MockClient.streaming((req, _) async {
        final path = req.url.path;
        final body = path.endsWith('update-manifest.json')
            ? served['m']
            : path.endsWith('update-manifest.json.sig')
            ? served['s']
            : path.endsWith('os.tar.zst.sig')
            ? served['sig']
            : path.endsWith('os.tar.zst')
            ? served['bundle']
            : null;
        if (body == null) return http.StreamedResponse(Stream.value([]), 404);
        return http.StreamedResponse(Stream.value(body), 200);
      });
      return OsUpdater(
        currentVersion: current,
        httpClient: client,
        workDir: Directory('${dir.path}/os-update'),
        stateDir: dir,
        publicKey: _pub,
        manifestUrl: Uri.parse('https://example.com/update-manifest.json'),
        run: run,
      );
    }

    test('新しい版を見つけ、署名と一式を root のスクリプトへ決まった形で渡す', () async {
      final calls = <List<String>>[];
      Uint8List? seenBundle;
      String? seenSig;
      final dir = _app('os1');
      final u = osUpdater(osServed(), dir, (exe, args) async {
        calls.add([exe, ...args]);
        if (args.contains('apply')) {
          // 渡した時点では、ファイルが置かれている
          seenBundle = File(args[args.length - 2]).readAsBytesSync();
          seenSig = File(args.last).readAsStringSync();
        }
        return ProcessResult(0, 0, 'OK 1.1.0\n', '');
      });
      final check = await u.check();
      expect(check.status, UpdateStatus.available);
      expect(check.asset!.version, '1.1.0');
      await u.install(check);
      final apply = calls.single;
      expect(apply.take(3).toList(), ['sudo', '-n', OsUpdater.helper]);
      expect(apply[3], 'apply');
      expect(apply[4], '${dir.path}/os-update/bundle.tar.zst');
      expect(apply[5], '${dir.path}/os-update/bundle.tar.zst.sig');
      expect(seenBundle!.length, 5000);
      expect(seenSig, 'c2ln');
      expect(
        Directory('${dir.path}/os-update').existsSync(),
        isFalse,
        reason: '終わったら消す',
      );
    }, skip: skip);

    test('同じ版・古い版は更新なし。root のスクリプトが断ったら理由を出す', () async {
      final served = osServed();
      var u = osUpdater(
        served,
        _app('os2'),
        (e, a) async => ProcessResult(0, 0, '', ''),
        current: '1.1.0',
      );
      expect((await u.check()).status, UpdateStatus.upToDate);

      u = osUpdater(
        served,
        _app('os3'),
        (e, a) async => ProcessResult(0, 1, '', 'ERROR 署名が合いません。取り込みません\n'),
      );
      final check = await u.check();
      await expectLater(u.install(check), _rejects('署名が合いません'));
      expect(Directory('${_app('os3').path}/os-update').existsSync(), isFalse);
    }, skip: skip);

    test('一式が案内の SHA-256 と違えば、root へ渡さない', () async {
      final served = osServed();
      served['bundle'] = [...served['bundle']!.sublist(1), 0];
      var called = false;
      final u = osUpdater(served, _app('os4'), (e, a) async {
        called = true;
        return ProcessResult(0, 0, '', '');
      });
      await expectLater(u.install(await u.check()), _rejects('案内と合いません'));
      expect(called, isFalse);
    }, skip: skip);

    test('状態の読み取りと、起動の確認の呼び出し', () async {
      final state = OsUpdateState.parse(
        'version=1.1.0\npending=yes\nrollback=yes\nrollback_from=1.0.0\nlast_result=applied\n',
      );
      expect(
        [state.version, state.pending, state.canRollback, state.rollbackFrom],
        ['1.1.0', true, true, '1.0.0'],
      );
      final calls = <List<String>>[];
      await OsUpdater.confirmWhenStarted(
        after: Duration.zero,
        run: (e, a) async {
          calls.add([e, ...a]);
          return ProcessResult(0, 0, '', '');
        },
      );
      expect(calls.single, ['sudo', '-n', OsUpdater.helper, 'confirm']);
      // 仕組みがない OS（sudo がない）でも例外にしない
      await OsUpdater.confirmWhenStarted(
        after: Duration.zero,
        run: (e, a) async => throw const ProcessException('sudo', []),
      );
    });
  });

  group('画面', () {
    late _FakeUpdater fake;
    late _FakeOs fakeOs;
    var restarted = 0;
    var rebooted = 0;

    setUp(() {
      fake = _FakeUpdater();
      fakeOs = _FakeOs();
      restarted = 0;
      rebooted = 0;
      UpdateView.osUpdaterFactory = () => fakeOs;
      UpdateView.reboot = () => rebooted++;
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

    testWidgets('OS の更新を確認して取り込み、再起動する', (tester) async {
      await open(tester, const Size(1280, 800));
      await tester.scrollUntilVisible(find.text('更新を確認する'), 100);
      await tester.tap(find.text('更新を確認する'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(find.text('OS を更新する'), 100);
      expect(find.textContaining('OS の新しい版 1.1.0 があります'), findsOneWidget);
      await tester.tap(find.text('OS を更新する'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('更新して再起動する'));
      await tester.pumpAndSettle();
      expect(fakeOs.installed, ['1.1.0']);
      expect(find.text('再起動します'), findsOneWidget);
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(rebooted, 1);
    });

    testWidgets('OS の更新の確認待ちの間は続けて更新できない／戻せる', (tester) async {
      fakeOs.stateValue = const OsUpdateState(
        version: '1.1.0',
        pending: true,
        canRollback: true,
        rollbackFrom: '1.0.0',
      );
      await open(tester, const Size(1280, 800));
      await tester.pump();
      await tester.scrollUntilVisible(find.textContaining('起動を確かめています'), 100);
      expect(
        find.textContaining('OS を 1.0.0 に戻す'),
        findsNothing,
        reason: '確認待ちの間は戻すボタンを出さない',
      );
    });

    testWidgets('取り込み済みの OS は、前の版に戻せる', (tester) async {
      fakeOs.stateValue = const OsUpdateState(
        version: '1.1.0',
        pending: false,
        canRollback: true,
        rollbackFrom: '1.0.0',
      );
      await open(tester, const Size(1280, 800));
      await tester.pump();
      await tester.scrollUntilVisible(find.text('OS を 1.0.0 に戻す'), 100);
      await tester.tap(find.text('OS を 1.0.0 に戻す'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('戻して再起動する'));
      await tester.pumpAndSettle();
      expect(fakeOs.rolledBack, 1);
      await tester.tap(find.text('OK'));
      await tester.pumpAndSettle();
      expect(rebooted, 1);
    });

    testWidgets('OS の更新の仕組みがない（古い）OS では、OS の欄を出さない', (tester) async {
      fakeOs.stateValue = null;
      await open(tester, const Size(1280, 800));
      await tester.pump();
      expect(find.text('OS の更新'), findsNothing);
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

/// root のスクリプトも通信も使わず、OS の更新の画面の動きだけを確かめるための更新係
class _FakeOs extends OsUpdater {
  _FakeOs() : super(currentVersion: '1.0.0');

  OsUpdateState? stateValue = const OsUpdateState(
    version: '1.0.0',
    pending: false,
    canRollback: false,
  );
  final installed = <String>[];
  int rolledBack = 0;

  static final _asset = ReleaseAsset(
    version: '1.1.0',
    url: Uri.parse('https://example.com/os.tar.zst'),
    sha256: 'b' * 64,
    size: 2 * 1024 * 1024,
    notes: '起動の設定を改善',
  );

  @override
  Future<OsUpdateCheck> check() async => OsUpdateCheck(
    UpdateStatus.available,
    UpdateManifest(
      issuedAt: DateTime.utc(2026, 12, 5),
      channel: 'stable',
      os: _asset,
    ),
    _asset,
  );

  @override
  Future<void> install(
    OsUpdateCheck check, {
    void Function(int received, int total)? onProgress,
  }) async {
    installed.add(check.asset!.version);
    onProgress?.call(1, 1);
  }

  @override
  Future<void> rollback() async => rolledBack++;

  @override
  Future<OsUpdateState> state() async {
    final v = stateValue;
    if (v == null) throw const UpdateException('仕組みがありません');
    return v;
  }
}
