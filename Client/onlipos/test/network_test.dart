// OnLiPosOS のネットワークの設定（nmcli は差し替える）
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onlipos/os/device_profile.dart';
import 'package:onlipos/os/network.dart';
import 'package:onlipos/os/network_view.dart';
import 'package:onlipos/ui/app_theme.dart';
import 'package:onlipos/ui/screen_keyboard.dart';
import 'package:onlipos/ui/status_footer.dart';

/// nmcli の代わり。呼ばれた引数を覚え、決まった出力を返す
class FakeNmcli {
  final calls = <List<String>>[];
  String devices =
      'enp2s0:ethernet:connected:Wired connection 1\n'
      'wlp1s0:wifi:disconnected:\n'
      'lo:loopback:connected (externally):lo\n';
  String wifi =
      ' :Shop-WiFi:82:WPA2\n'
      ' :Shop-WiFi:40:WPA2\n'
      ' :Guest\\:Free:35:\n'
      ' ::20:WPA2\n';
  String? failWith;

  /// 残っている Wi-Fi の設定の IP（method・addresses・gateway・dns の順）
  String savedIp = 'auto\n';

  /// 前にパスワードを間違えて残った接続の設定
  String profiles =
      'uuid-old:802-11-wireless\n'
      'uuid-other:802-11-wireless\n'
      'uuid-wired:802-3-ethernet\n';

  Future<ProcessResult> call(String command, List<String> args) async {
    calls.add(args);
    if (failWith != null && args.contains('up')) {
      return ProcessResult(0, 1, '', failWith);
    }
    String out = '';
    if (args.join(' ') == '-t -f UUID,TYPE connection show') {
      out = profiles;
    } else if (args.contains('802-11-wireless.ssid')) {
      out = args.last == 'uuid-old' ? 'Shop-WiFi\n' : 'Neighbor\n';
    } else if (args.join(' ') == '-t -f DEVICE,TYPE,STATE,CONNECTION device') {
      out = devices;
    } else if (args.contains('IP4.ADDRESS,IP4.GATEWAY,IP4.DNS')) {
      out = args.last == 'enp2s0'
          ? 'IP4.ADDRESS[1]:192.168.10.23/24\nIP4.GATEWAY:192.168.10.1\nIP4.DNS[1]:192.168.10.1\n'
          : '';
    } else if (args.contains(
      'ipv4.method,ipv4.addresses,ipv4.gateway,ipv4.dns',
    )) {
      out = savedIp;
    } else if (args.contains('ipv4.method')) {
      out = 'auto\n';
    } else if (args.contains('wifi') && args.contains('list')) {
      out = wifi;
    }
    return ProcessResult(0, 0, out, '');
  }
}

void main() {
  late FakeNmcli fake;

  setUp(() {
    fake = FakeNmcli();
    NetworkManagerClient.instance = NetworkManagerClient(run: fake.call);
    ScreenKeyboard.instance.reset();
  });

  test('nmcli -t の「\\:」を項目の中の「:」として読む', () {
    expect(splitTerse(r'*:My\:Net:70:WPA2'), ['*', 'My:Net', '70', 'WPA2']);
    expect(splitTerse('a::c'), ['a', '', 'c']);
  });

  test('機器は有線と Wi-Fi だけ。Wi-Fi は同じ名前を1つにまとめ、強い順', () async {
    final nm = NetworkManagerClient.instance;
    final devices = await nm.devices();
    expect(devices.map((d) => d.name), ['enp2s0', 'wlp1s0']);
    expect(devices.first.connected, isTrue);
    final wifi = await nm.wifiNetworks();
    expect(wifi.map((w) => w.ssid), ['Shop-WiFi', 'Guest:Free']);
    expect(wifi.first.signal, 82);
    expect(wifi.last.secured, isFalse);
    final ip = await nm.currentIp(devices.first);
    expect(ip.address, '192.168.10.23');
    expect(ip.prefix, 24);
    expect(ip.dhcp, isTrue);
  });

  test('固定 IP は接続の設定を書き換えてつなぎ直す', () async {
    final nm = NetworkManagerClient.instance;
    final wired = (await nm.devices()).first;
    await nm.setIp(
      wired,
      const IpConfig(
        dhcp: false,
        address: '192.168.10.50',
        prefix: 24,
        gateway: '192.168.10.1',
        dns: ['192.168.10.1', '8.8.8.8'],
      ),
    );
    final modify = fake.calls.firstWhere((c) => c.contains('modify'));
    expect(
      modify,
      containsAllInOrder([
        'Wired connection 1',
        'ipv4.method',
        'manual',
        'ipv4.addresses',
        '192.168.10.50/24',
        'ipv4.gateway',
        '192.168.10.1',
        'ipv4.dns',
        '192.168.10.1 8.8.8.8',
      ]),
    );
    expect(fake.calls.last, containsAllInOrder(['connection', 'up']));
  });

  test('前に失敗して残った設定は消してから、暗号の方式を指定して作り直す', () async {
    await NetworkManagerClient.instance.connectWifi(
      'Shop-WiFi',
      password: 'secret123',
      security: 'WPA2',
    );
    final deletes = fake.calls.where((c) => c.contains('delete')).toList();
    expect(deletes, [
      ['connection', 'delete', 'uuid-old'],
    ]);
    final add = fake.calls.firstWhere((c) => c.contains('add'));
    expect(
      add,
      containsAllInOrder([
        'ssid',
        'Shop-WiFi',
        'wifi-sec.key-mgmt',
        'wpa-psk',
        'wifi-sec.psk',
        'secret123',
      ]),
    );
    expect(fake.calls.last, [
      '--wait',
      '30',
      'connection',
      'up',
      'onliposos-wifi-Shop-WiFi',
    ]);
  });

  test('つなげなかったら作った設定を消す（次は新しいパスワードで作り直す）', () async {
    fake.failWith = 'Error: Connection activation failed: Secrets were required, but not provided.';
    await expectLater(
      NetworkManagerClient.instance.connectWifi('Shop-WiFi', password: 'bad'),
      throwsA(isA<NetworkException>()),
    );
    expect(fake.calls.last, [
      'connection',
      'delete',
      'onliposos-wifi-Shop-WiFi',
    ]);
  });

  test('802.1X の Wi-Fi は wpa-eap とユーザー名・パスワードで作る', () async {
    await NetworkManagerClient.instance.connectWifi(
      'Corp',
      eap: const EapCredentials(
        identity: 'pos1',
        password: 'pw',
        domain: 'radius.example.com',
      ),
    );
    final add = fake.calls.firstWhere((c) => c.contains('add'));
    expect(
      add,
      containsAllInOrder([
        'wifi-sec.key-mgmt',
        'wpa-eap',
        '802-1x.eap',
        'peap',
        '802-1x.phase2-auth',
        'mschapv2',
        '802-1x.identity',
        'pos1',
        '802-1x.password',
        'pw',
        '802-1x.system-ca-certs',
        'yes',
        '802-1x.domain-suffix-match',
        'radius.example.com',
      ]),
    );
    expect(add, isNot(contains('wifi-sec.psk')));
  });

  test('有線の 802.1X を設定し、WireGuard の設定を取り込んでつなぐ', () async {
    final nm = NetworkManagerClient.instance;
    final wired = (await nm.devices()).first;
    await nm.setWired8021x(
      wired,
      const EapCredentials(method: 'ttls', identity: 'pos1', password: 'pw'),
    );
    expect(
      fake.calls.firstWhere((c) => c.contains('modify')),
      containsAllInOrder([
        'Wired connection 1',
        '802-1x.eap',
        'ttls',
        '802-1x.phase2-auth',
        'pap',
      ]),
    );

    fake.calls.clear();
    await nm.setWireGuard('[Interface]\nPrivateKey = x\n[Peer]\n');
    final import = fake.calls.firstWhere((c) => c.contains('import'));
    expect(import.take(4), ['connection', 'import', 'type', 'wireguard']);
    expect(import.last, endsWith('/onliposos-vpn.conf'));
    // 鍵を含むファイルは残さない
    expect(File(import.last).existsSync(), isFalse);
    expect(fake.calls.last, [
      '--wait',
      '30',
      'connection',
      'up',
      'onliposos-vpn',
    ]);
  });

  test('端末の一括設定を Wi-Fi と客用表示に反映する', () async {
    final display = <bool>[];
    DeviceProfileService.setCustomerDisplay = (v) async => display.add(v);
    final errors = await DeviceProfileService.apply({
      'wifi': {
        'ssid': 'Shop-WiFi',
        'hidden': false,
        'security': 'psk',
        'password': 'secret123',
      },
      'eap': null,
      'wired_8021x': false,
      'vpn': null,
      'customer_display': 'on',
    });
    expect(errors, isEmpty);
    expect(
      fake.calls.firstWhere((c) => c.contains('add')),
      containsAllInOrder(['wifi-sec.psk', 'secret123']),
    );
    // 802.1X を使わない有線は、今の設定に 802.1X がなければ変えない
    expect(fake.calls.where((c) => c.contains('remove')), isEmpty);
    expect(display, [true]);

    fake.failWith =
        'Error: Connection activation failed: Secrets were required';
    final failed = await DeviceProfileService.apply({
      'wifi': {'ssid': 'Shop-WiFi', 'security': 'psk', 'password': 'bad'},
      'customer_display': 'keep',
    });
    expect(failed.single, startsWith('Wi-Fi: '));
  });

  test('WPA3 だけのネットワークは SAE', () {
    expect(NetworkManagerClient.keyManagement('WPA3'), 'sae');
    expect(NetworkManagerClient.keyManagement('WPA2 WPA3'), 'wpa-psk');
    expect(NetworkManagerClient.keyManagement('WPA2'), 'wpa-psk');
  });

  test('パスワードが違うときは分かる言葉にする', () async {
    fake.failWith = 'Error: Connection activation failed: Secrets were required, but not provided.';
    expect(
      NetworkManagerClient.instance.connectWifi('Shop-WiFi', password: 'x'),
      throwsA(
        isA<NetworkException>().having(
          (e) => e.message,
          'message',
          contains('パスワードが違う'),
        ),
      ),
    );
  });

  test('Wi-Fi の固定 IP は、つないでいるネットワークの設定を書き換える', () async {
    fake.devices = 'wlp1s0:wifi:connected:onliposos-wifi-Shop-WiFi\n';
    final nm = NetworkManagerClient.instance;
    await nm.setIp(
      (await nm.devices()).single,
      const IpConfig(dhcp: false, address: '192.168.10.60'),
    );
    expect(
      fake.calls.firstWhere((c) => c.contains('modify')),
      containsAllInOrder([
        'onliposos-wifi-Shop-WiFi',
        'manual',
        '192.168.10.60/24',
      ]),
    );
    expect(fake.calls.where((c) => c.contains('add')), isEmpty);
  });

  test('つなぎ直しても固定 IP は残る（一度失敗しても）', () async {
    fake.savedIp = 'manual\n192.168.10.60/24\n192.168.10.1\n192.168.10.1\n';
    final nm = NetworkManagerClient.instance;
    fake.failWith = 'Secrets were required, but not provided';
    await expectLater(
      nm.connectWifi('Shop-WiFi', password: 'bad'),
      throwsA(isA<NetworkException>()),
    );
    fake
      ..failWith = null
      ..profiles = ''
      ..calls.clear();
    await nm.connectWifi('Shop-WiFi', password: 'secret123');
    expect(
      fake.calls.firstWhere((c) => c.contains('add')),
      containsAllInOrder([
        'ipv4.method',
        'manual',
        'ipv4.addresses',
        '192.168.10.60/24',
        'ipv4.gateway',
        '192.168.10.1',
      ]),
    );
  });

  test('IPv4 のアドレスか確かめる', () {
    expect(isIpv4('192.168.1.50'), isTrue);
    expect(isIpv4('192.168.1'), isFalse);
    expect(isIpv4('192.168.1.256'), isFalse);
    expect(isIpv4('01.2.3.4'), isFalse);
  });

  Future<void> pump(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        builder: withStatusFooter,
        home: const NetworkView(),
      ),
    );
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  for (final size in const [Size(1280, 800), Size(760, 400)]) {
    testWidgets('有線と Wi-Fi の状態を出す（$size）', (tester) async {
      await pump(tester, size);
      expect(tester.takeException(), isNull);
      expect(find.text('有線 LAN（enp2s0）'), findsOneWidget);
      expect(find.textContaining('IP 192.168.10.23'), findsOneWidget);
      await tester.scrollUntilVisible(find.text('Guest:Free'), 200);
      expect(find.text('Shop-WiFi'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('Wi-Fi を選んでパスワードを入れてつなぐ', (tester) async {
    await pump(tester, const Size(1280, 800));
    await tester.scrollUntilVisible(find.text('Shop-WiFi'), 200);
    await tester.tap(find.text('Shop-WiFi'));
    await tester.pumpAndSettle();
    expect(find.text('「Shop-WiFi」につなぐ'), findsOneWidget);
    await tester.enterText(find.byType(EditableText).last, 'secret123');
    await tester.tap(find.text('つなぐ'));
    await tester.pump(const Duration(milliseconds: 100));
    final add = fake.calls.firstWhere((c) => c.contains('add'));
    expect(
      add,
      containsAllInOrder(['ssid', 'Shop-WiFi', 'wifi-sec.psk', 'secret123']),
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('つないでいる Wi-Fi には IP の設定が出る', (tester) async {
    fake.devices = 'wlp1s0:wifi:connected:onliposos-wifi-Shop-WiFi\n';
    await pump(tester, const Size(760, 400));
    await tester.scrollUntilVisible(find.text('Wi-Fi の IP アドレス（wlp1s0）'), 200);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('固定 IP のアドレスが正しくなければ保存しない', (tester) async {
    await pump(tester, const Size(1280, 800));
    await tester.tap(find.text('固定 IP'));
    await tester.pump();
    await tester.enterText(
      find.widgetWithText(TextField, 'IP アドレス'),
      '192.168.10',
    );
    await tester.ensureVisible(find.text('この設定でつなぎ直す'));
    await tester.tap(find.text('この設定でつなぎ直す'));
    await tester.pump();
    expect(find.textContaining('IP アドレスが正しくありません'), findsOneWidget);
    expect(fake.calls.where((c) => c.contains('modify')), isEmpty);
    await tester.pumpWidget(const SizedBox());
  });
}
