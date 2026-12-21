// ゼロタッチ設定ファイル（onlipos-provision.json）の読み込み・ネットワークの設定・登録コードでの登録
import 'dart:convert';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onlipos/os/network.dart';
import 'package:onlipos/os/ztp/provision_file.dart';
import 'package:onlipos/os/ztp/provision_view.dart';
import 'package:onlipos/os/ztp/provisioner.dart';
import 'package:onlipos/ui/app_theme.dart';
import 'package:onlipos/ui/status_footer.dart';

Map<String, dynamic> _json({
  int terminals = 1,
  Map<String, dynamic>? network,
  Object? mode = 'install',
}) => {
  'format': 'onlipos-provision',
  'version': 1,
  'server': 'https://pos.example.com/',
  'account': 'acme',
  'store': {'id': 'honten', 'name': '本店'},
  'os': {'mode': mode},
  'expires_at': '2027-01-04T10:00:00+09:00',
  'network':
      network ??
      {
        'wifi': null,
        'eap': null,
        'wired_8021x': false,
        'ipv4': {'interface': 'ethernet', 'method': 'auto'},
      },
  'terminals': [
    for (var i = 1; i <= terminals; i++)
      {
        'id': 'pos$i',
        'name': 'レジ$i',
        'code': 'code$i',
        'address': '192.168.1.2$i',
      },
  ],
};

ProvisionFile _file({
  int terminals = 1,
  Map<String, dynamic>? network,
  Object? mode = 'install',
}) => ProvisionFile.parse(
  jsonEncode(_json(terminals: terminals, network: network, mode: mode)),
);

/// nmcli の代わり（呼ばれた引数を覚える）
class _Nmcli {
  final calls = <List<String>>[];
  bool wifiConnected = false;

  Future<ProcessResult> call(String command, List<String> args) async {
    calls.add(args);
    var out = '';
    final joined = args.join(' ');
    if (joined == '-t -f DEVICE,TYPE,STATE,CONNECTION device') {
      out =
          'enp1s0:ethernet:unavailable:\n'
          'enp2s0:ethernet:connected:Wired connection 1\n'
          '${wifiConnected ? 'wlp1s0:wifi:connected:onliposos-wifi-shop-wifi' : 'wlp1s0:wifi:disconnected:'}\n';
    } else if (joined == '-t -f UUID,TYPE connection show') {
      out = '';
    } else if (args.contains('up') && joined.contains('onliposos-wifi-')) {
      wifiConnected = true;
    }
    return ProcessResult(0, 0, out, '');
  }
}

void main() {
  group('ProvisionFile', () {
    test('読み込み、端末IDで端末を選び、その端末の分だけにできる', () {
      final file = _file(terminals: 3);
      expect(file.server, 'https://pos.example.com/');
      expect(file.storeName, '本店');
      expect(file.osMode, 'install');
      expect(file.needsTerminalId, isTrue);
      expect(file.terminal('POS2')?.code, 'code2');
      expect(file.terminal(' pos3 ')?.name, 'レジ3');
      expect(file.terminal('pos9'), isNull);
      final single = ProvisionFile.parse(
        file.forTerminal(file.terminal('pos2')!),
      );
      expect(single.needsTerminalId, isFalse);
      expect(single.terminals.single.address, '192.168.1.22');
      expect(single.storeId, 'honten');
      expect(_file(mode: null).osMode, isNull);
      expect(_file(mode: 'format-disk').osMode, isNull);
    });

    test('形式の違うファイルは理由を付けて断る', () {
      void rejects(String text, String message) => expect(
        () => ProvisionFile.parse(text),
        throwsA(
          isA<ProvisionFormatException>().having(
            (e) => e.message,
            'message',
            contains(message),
          ),
        ),
      );
      rejects('not json', 'JSON ではありません');
      rejects('{"format":"other"}', 'ゼロタッチ設定ファイルではありません');
      rejects(jsonEncode({..._json(), 'version': 2}), '新しい形式');
      rejects(jsonEncode({..._json(), 'server': 'ftp://x'}), '接続先');
      rejects(jsonEncode({..._json(), 'terminals': []}), '端末の情報');
      rejects(
        jsonEncode({
          ..._json(),
          'terminals': [
            {'id': 'pos1', 'code': ''},
          ],
        }),
        '端末の情報',
      );
    });
  });

  group('Provisioner', () {
    setUp(() => FlutterSecureStorage.setMockInitialValues({}));

    test('Wi-Fi につなぎ、その Wi-Fi を固定 IP にする', () async {
      final nmcli = _Nmcli();
      final provisioner = Provisioner(
        network: NetworkManagerClient(run: nmcli.call),
      );
      final file = _file(
        network: {
          'wifi': {
            'ssid': 'shop-wifi',
            'security': 'psk',
            'password': 'password1',
            'hidden': true,
          },
          'ipv4': {
            'interface': 'wifi',
            'method': 'manual',
            'prefix': 24,
            'gateway': '192.168.1.1',
            'dns': ['192.168.1.1', '8.8.8.8'],
          },
        },
      );
      final problems = await provisioner.applyNetwork(
        file.network,
        file.terminals.single,
      );
      expect(problems, isEmpty);
      final add = nmcli.calls.firstWhere(
        (c) => c.take(2).join(' ') == 'connection add',
      );
      expect(add, containsAllInOrder(['ssid', 'shop-wifi']));
      expect(add, containsAllInOrder(['802-11-wireless.hidden', 'yes']));
      expect(add, containsAllInOrder(['wifi-sec.psk', 'password1']));
      final modify = nmcli.calls.firstWhere(
        (c) => c.take(2).join(' ') == 'connection modify',
      );
      expect(modify[2], 'onliposos-wifi-shop-wifi');
      expect(
        modify,
        containsAllInOrder([
          'ipv4.method',
          'manual',
          'ipv4.addresses',
          '192.168.1.21/24',
          'ipv4.gateway',
          '192.168.1.1',
          'ipv4.dns',
          '192.168.1.1 8.8.8.8',
        ]),
      );
    });

    test('有線の固定 IP は、ケーブルがつながっている差し込み口に設定する', () async {
      final nmcli = _Nmcli();
      final provisioner = Provisioner(
        network: NetworkManagerClient(run: nmcli.call),
      );
      final file = _file(
        network: {
          'ipv4': {'interface': 'ethernet', 'method': 'manual', 'prefix': 16},
        },
      );
      expect(
        await provisioner.applyNetwork(file.network, file.terminals.single),
        isEmpty,
      );
      final modify = nmcli.calls.firstWhere(
        (c) => c.take(2).join(' ') == 'connection modify',
      );
      expect(modify[2], 'Wired connection 1');
      expect(modify, containsAllInOrder(['ipv4.addresses', '192.168.1.21/16']));
    });

    test('サーバーにつながったら登録コードで登録し、トークンを保存する', () async {
      final requests = <http.Request>[];
      final client = MockClient((request) async {
        requests.add(request);
        if (request.url.path == '/up') return http.Response('', 200);
        return http.Response(
          jsonEncode({
            'success': true,
            'token': 'new-token',
            'pos_id': 7,
            'user_login_name': 'acme',
            'store_ascii_name': 'honten',
            'next_receipt_sequence': 1,
          }),
          200,
          headers: {'content-type': 'application/json; charset=utf-8'},
        );
      });
      final steps = <ProvisionStep>[];
      final error = await http.runWithClient(
        () =>
            Provisioner(network: NetworkManagerClient(run: _Nmcli().call))
                .run(_file(), _file().terminals.single, onStep: steps.add),
        () => client,
      );
      expect(error, isNull);
      expect(steps, ProvisionStep.values);
      expect(
        requests.last.url.toString(),
        'https://pos.example.com/api/v1/pos_devices/enroll',
      );
      expect(jsonDecode(requests.last.body), {'code': 'code1'});
      const storage = FlutterSecureStorage();
      expect(await storage.read(key: 'LoginToken'), 'new-token');
      expect(await storage.read(key: 'AccessUrl'), 'https://pos.example.com');
      expect(await storage.read(key: 'ReceiptPosId'), '7');
    });

    test('使えないコード・つながらないサーバーは理由を返す', () async {
      final rejected = await http.runWithClient(
        () =>
            Provisioner(network: NetworkManagerClient(run: _Nmcli().call))
                .run(_file(), _file().terminals.single),
        () => MockClient((request) async {
          if (request.url.path == '/up') return http.Response('', 404);
          return http.Response(
            jsonEncode({
              'success': false,
              'message': '登録コードが正しくないか、すでに使われています。',
            }),
            401,
            headers: {'content-type': 'application/json; charset=utf-8'},
          );
        }),
      );
      expect(rejected, contains('すでに使われています'));

      final unreachable = await http.runWithClient(
        () => Provisioner(
          network: NetworkManagerClient(run: _Nmcli().call),
          serverWait: const Duration(milliseconds: 50),
          retryInterval: const Duration(milliseconds: 10),
        ).run(_file(), _file().terminals.single),
        () => MockClient((_) async => throw const SocketException('refused')),
      );
      expect(unreachable, contains('サーバー（https://pos.example.com/）につながりません'));
    });
  });

  group('ProvisionSource', () {
    test('読めないファイルは理由を付けて返す', () async {
      final dir = await Directory.systemTemp.createTemp('provision-test');
      addTearDown(() => dir.delete(recursive: true));
      final bad = File('${dir.path}/bad.json')..writeAsStringSync('{');
      final good = File('${dir.path}/good.json')
        ..writeAsStringSync(jsonEncode(_json()));
      ProvisionSource.pathsOverride = [
        '${dir.path}/none.json',
        bad.path,
        good.path,
      ];
      addTearDown(() => ProvisionSource.pathsOverride = null);
      final found = await ProvisionSource.find();
      expect(found?.path, bad.path);
      expect(found?.error, contains('JSON'));
      ProvisionSource.pathsOverride = [good.path];
      expect((await ProvisionSource.find())?.file?.storeName, '本店');
      ProvisionSource.pathsOverride = ['${dir.path}/none.json'];
      expect(await ProvisionSource.find(), isNull);
    });
  });

  group('ProvisionPage', () {
    Future<void> pump(
      WidgetTester tester,
      ProvisionFound found,
      Provisioner provisioner, {
      Size size = const Size(1280, 800),
    }) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          builder: withStatusFooter,
          home: ProvisionPage(found: found, provisioner: provisioner),
        ),
      );
      await tester.pumpAndSettle();
    }

    for (final size in const [Size(1280, 800), Size(760, 400)]) {
      testWidgets('1台のファイルはすぐに始め、失敗したら理由とやり直しを出す（$size）', (tester) async {
        final provisioner = _FakeProvisioner(
          'サーバー（https://pos.example.com/）につながりません。',
        );
        await pump(
          tester,
          ProvisionFound(path: '/x', file: _file()),
          provisioner,
          size: size,
        );
        expect(provisioner.ran, ['pos1']);
        expect(find.textContaining('レジ1（端末ID: pos1）'), findsOneWidget);
        expect(find.textContaining('につながりません'), findsOneWidget);
        expect(find.text('もう一度試す'), findsOneWidget);
        expect(find.text('手動で初期設定する'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await tester.ensureVisible(find.text('もう一度試す'));
        await tester.tap(find.text('もう一度試す'));
        await tester.pumpAndSettle();
        expect(provisioner.ran, ['pos1', 'pos1']);
      });
    }

    testWidgets('複数台のファイルは端末IDを入れてから始める', (tester) async {
      final provisioner = _FakeProvisioner('だめ');
      await pump(
        tester,
        ProvisionFound(path: '/x', file: _file(terminals: 2)),
        provisioner,
      );
      expect(provisioner.ran, isEmpty);
      expect(find.text('端末IDを入力してください'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'pos2');
      await tester.tap(find.text('この端末として設定する'));
      await tester.pumpAndSettle();
      expect(provisioner.ran, ['pos2']);
      expect(find.text('端末IDを入れ直す'), findsOneWidget);
    });

    testWidgets('読めないファイルは手動の初期設定へ案内する', (tester) async {
      await pump(
        tester,
        const ProvisionFound(path: '/x', error: '設定ファイルを読めません（JSON ではありません）。'),
        _FakeProvisioner(null),
      );
      expect(find.text('ゼロタッチ設定ファイルを使えません'), findsOneWidget);
      expect(find.textContaining('JSON ではありません'), findsOneWidget);
      expect(find.text('手動で初期設定する'), findsOneWidget);
    });
  });
}

class _FakeProvisioner extends Provisioner {
  _FakeProvisioner(this.result);

  final String? result;
  final ran = <String>[];

  @override
  Future<String?> run(
    ProvisionFile file,
    ProvisionTerminal terminal, {
    void Function(ProvisionStep step)? onStep,
    List<String>? warnings,
  }) async {
    ran.add(terminal.id);
    onStep?.call(ProvisionStep.network);
    onStep?.call(ProvisionStep.server);
    return result;
  }
}
