/// OnLiPosOS のネットワークの設定（Wi-Fi・有線）。OS の NetworkManager を `nmcli` で操作する。
/// Client（pos ユーザー）には polkit で NetworkManager の操作を許してある。
library;

import 'dart:io';

/// `nmcli -t` の1行を、「:」で区切られた項目に分ける（項目の中の「:」は「\:」になっている）
List<String> splitTerse(String line) {
  final fields = <String>[];
  final current = StringBuffer();
  for (var i = 0; i < line.length; i++) {
    final c = line[i];
    if (c == r'\' && i + 1 < line.length) {
      current.write(line[++i]);
    } else if (c == ':') {
      fields.add(current.toString());
      current.clear();
    } else {
      current.write(c);
    }
  }
  fields.add(current.toString());
  return fields;
}

enum NetworkDeviceType { ethernet, wifi }

class NetworkDevice {
  const NetworkDevice({
    required this.name,
    required this.type,
    required this.state,
    this.connection = '',
  });

  /// enp2s0 / wlp1s0 など
  final String name;
  final NetworkDeviceType type;

  /// connected / disconnected / unavailable（ケーブルが抜けている）など
  final String state;

  /// 使っている接続の設定の名前
  final String connection;

  bool get connected => state == 'connected';

  String get stateLabel => switch (state) {
    'connected' => 'つながっています',
    'connecting' ||
    'connecting (getting IP configuration)' ||
    'connecting (prepare)' ||
    'connecting (configuring)' => 'つないでいます',
    'unavailable' =>
      type == NetworkDeviceType.ethernet ? 'ケーブルがつながっていません' : '使えません',
    'disconnected' => 'つながっていません',
    _ => state,
  };
}

/// いまの IP の設定
class IpConfig {
  const IpConfig({
    this.dhcp = true,
    this.address = '',
    this.prefix = 24,
    this.gateway = '',
    this.dns = const [],
  });

  final bool dhcp;
  final String address;
  final int prefix;
  final String gateway;
  final List<String> dns;
}

class WifiNetwork {
  const WifiNetwork({
    required this.ssid,
    required this.signal,
    required this.security,
    this.inUse = false,
  });

  final String ssid;

  /// 0〜100
  final int signal;

  /// WPA2 など。空ならパスワードなし
  final String security;
  final bool inUse;

  bool get secured => security.isNotEmpty && security != '--';
}

/// 802.1X（企業向けの Wi-Fi・有線の認証）のユーザー名とパスワード
class EapCredentials {
  const EapCredentials({
    this.method = 'peap',
    required this.identity,
    required this.password,
    this.anonymousIdentity = '',
    this.domain = '',
  });

  factory EapCredentials.fromJson(Map<String, dynamic> json) => EapCredentials(
    method: '${json['method'] ?? 'peap'}',
    identity: '${json['identity'] ?? ''}',
    password: '${json['password'] ?? ''}',
    anonymousIdentity: '${json['anonymous_identity'] ?? ''}',
    domain: '${json['domain'] ?? ''}',
  );

  /// peap（MSCHAPv2）/ ttls（PAP）
  final String method;
  final String identity;
  final String password;
  final String anonymousIdentity;

  /// 入れると、OS の証明書でサーバーを確かめ、このドメインのサーバーにだけつなぐ
  final String domain;

  /// nmcli の 802-1x の設定
  List<String> get arguments => [
    '802-1x.eap',
    method == 'ttls' ? 'ttls' : 'peap',
    '802-1x.phase2-auth',
    method == 'ttls' ? 'pap' : 'mschapv2',
    '802-1x.identity',
    identity,
    '802-1x.password',
    password,
    if (anonymousIdentity.isNotEmpty) ...[
      '802-1x.anonymous-identity',
      anonymousIdentity,
    ],
    if (domain.isNotEmpty) ...[
      '802-1x.system-ca-certs',
      'yes',
      '802-1x.domain-suffix-match',
      domain,
    ],
  ];
}

class NetworkException implements Exception {
  const NetworkException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// nmcli を呼ぶ（テストで差し替える）
typedef CommandRunner = Future<ProcessResult> Function(
  String command,
  List<String> arguments,
);

class NetworkManagerClient {
  NetworkManagerClient({CommandRunner? run}) : _run = run ?? Process.run;

  static NetworkManagerClient instance = NetworkManagerClient();

  final CommandRunner _run;

  /// 作り直す前の設定にあった固定 IP（SSID ごと）。つなげるまで覚えておく
  final _staticIps = <String, List<String>>{};

  Future<String> _nmcli(List<String> arguments) async {
    final ProcessResult result;
    try {
      result = await _run('nmcli', arguments);
    } on ProcessException {
      throw const NetworkException('ネットワークの設定を変えられません（nmcli がありません）。');
    }
    if (result.exitCode != 0) {
      final message = '${result.stderr}'.trim();
      throw NetworkException(_friendly(message));
    }
    return '${result.stdout}';
  }

  static String _friendly(String message) {
    final lower = message.toLowerCase();
    if (lower.contains('secrets were required') ||
        lower.contains('802-11-wireless-security.psk') ||
        lower.contains('invalid passphrase')) {
      return 'パスワードが違うか、短すぎます。';
    }
    if (lower.contains('802-1x') || lower.contains('eap')) {
      return '802.1X の認証ができませんでした。ユーザー名・パスワード・方式を確かめてください。';
    }
    if (lower.contains('no network with ssid')) {
      return 'そのネットワークが見つかりません。電波の届く場所か確かめてください。';
    }
    if (lower.contains('timeout') || lower.contains('timed out')) {
      return 'つなぐのに時間がかかりすぎました。もう一度試してください。';
    }
    return message.isEmpty ? 'ネットワークの設定を変えられませんでした。' : message;
  }

  /// 有線と Wi-Fi の機器（ループバックなどは除く）
  Future<List<NetworkDevice>> devices() async {
    final out = await _nmcli([
      '-t',
      '-f',
      'DEVICE,TYPE,STATE,CONNECTION',
      'device',
    ]);
    final devices = <NetworkDevice>[];
    for (final line in out.split('\n')) {
      if (line.trim().isEmpty) continue;
      final f = splitTerse(line);
      if (f.length < 4) continue;
      final type = switch (f[1]) {
        'ethernet' => NetworkDeviceType.ethernet,
        'wifi' => NetworkDeviceType.wifi,
        _ => null,
      };
      if (type == null) continue;
      devices.add(
        NetworkDevice(name: f[0], type: type, state: f[2], connection: f[3]),
      );
    }
    return devices;
  }

  /// 機器のいまのアドレス（つながっていなければ空）
  Future<IpConfig> currentIp(NetworkDevice device) async {
    final out = await _nmcli([
      '-t',
      '-f',
      'IP4.ADDRESS,IP4.GATEWAY,IP4.DNS',
      'device',
      'show',
      device.name,
    ]);
    var address = '', gateway = '';
    var prefix = 24;
    final dns = <String>[];
    for (final line in out.split('\n')) {
      final i = line.indexOf(':');
      if (i < 0) continue;
      final key = line.substring(0, i);
      final value = line.substring(i + 1).trim();
      if (key.startsWith('IP4.ADDRESS') && address.isEmpty) {
        final parts = value.split('/');
        address = parts.first;
        if (parts.length > 1) prefix = int.tryParse(parts[1]) ?? 24;
      } else if (key == 'IP4.GATEWAY') {
        gateway = value;
      } else if (key.startsWith('IP4.DNS') && value.isNotEmpty) {
        dns.add(value);
      }
    }
    var dhcp = true;
    if (device.connection.isNotEmpty) {
      final method = await _nmcli([
        '-t',
        '-g',
        'ipv4.method',
        'connection',
        'show',
        device.connection,
      ]);
      dhcp = method.trim() != 'manual';
    }
    return IpConfig(
      dhcp: dhcp,
      address: address,
      prefix: prefix,
      gateway: gateway,
      dns: dns,
    );
  }

  /// 近くの Wi-Fi（強い順、同じ名前は1つにまとめる）
  Future<List<WifiNetwork>> wifiNetworks({bool rescan = true}) async {
    final out = await _nmcli([
      '-t',
      '-f',
      'IN-USE,SSID,SIGNAL,SECURITY',
      'device',
      'wifi',
      'list',
      '--rescan',
      rescan ? 'yes' : 'auto',
    ]);
    final bySsid = <String, WifiNetwork>{};
    for (final line in out.split('\n')) {
      if (line.trim().isEmpty) continue;
      final f = splitTerse(line);
      if (f.length < 4 || f[1].isEmpty) continue;
      final network = WifiNetwork(
        inUse: f[0].trim() == '*',
        ssid: f[1],
        signal: int.tryParse(f[2]) ?? 0,
        security: f[3],
      );
      final old = bySsid[network.ssid];
      if (old == null || network.inUse || network.signal > old.signal) {
        bySsid[network.ssid] = WifiNetwork(
          ssid: network.ssid,
          signal: network.signal,
          security: network.security,
          inUse: network.inUse || (old?.inUse ?? false),
        );
      }
    }
    return bySsid.values.toList()..sort((a, b) {
      if (a.inUse != b.inUse) return a.inUse ? -1 : 1;
      return b.signal.compareTo(a.signal);
    });
  }

  /// Wi-Fi につなぐ（パスワードなしのネットワークは password を空に）。
  ///
  /// `nmcli device wifi connect` は、前にパスワードを間違えて残った接続の設定を書き換えようとして
  /// 「802-11-wireless-security.key-mgmt: property is missing」で失敗し続けることがある。
  /// そのため、同じ名前（SSID）の設定は消してから、暗号の方式をはっきり指定して作り直す。
  /// つなげなかったときは、作った設定も消す（次に試すときにまっさらから始める）。
  Future<void> connectWifi(
    String ssid, {
    String password = '',
    bool hidden = false,
    String security = '',
    EapCredentials? eap,
  }) async {
    await deleteWifiProfiles(ssid);
    final name = 'onliposos-wifi-$ssid';
    await _nmcli([
      'connection',
      'add',
      'type',
      'wifi',
      'con-name',
      name,
      'ssid',
      ssid,
      'connection.autoconnect',
      'yes',
      ...?_staticIps[ssid],
      if (hidden) ...['802-11-wireless.hidden', 'yes'],
      if (eap != null) ...[
        'wifi-sec.key-mgmt',
        'wpa-eap',
        ...eap.arguments,
      ] else if (password.isNotEmpty) ...[
        'wifi-sec.key-mgmt',
        keyManagement(security),
        'wifi-sec.psk',
        password,
      ],
    ]);
    try {
      await _nmcli(['--wait', '30', 'connection', 'up', name]);
      _staticIps.remove(ssid);
    } on NetworkException {
      try {
        await _nmcli(['connection', 'delete', name]);
      } on NetworkException {
        // 消せなくても、次につなぐときに消す
      }
      rethrow;
    }
  }

  /// 暗号の方式。WPA3 だけのネットワークは SAE、それ以外（WPA2 / WPA2+WPA3）は WPA-PSK
  static String keyManagement(String security) {
    final s = security.toUpperCase();
    return s.contains('WPA3') && !s.contains('WPA2') && !s.contains('WPA1')
        ? 'sae'
        : 'wpa-psk';
  }

  /// 同じ名前（SSID）の Wi-Fi の接続の設定をすべて消す
  Future<void> deleteWifiProfiles(String ssid) async {
    final out = await _nmcli(['-t', '-f', 'UUID,TYPE', 'connection', 'show']);
    for (final line in out.split('\n')) {
      final f = splitTerse(line);
      if (f.length < 2 || f[1] != '802-11-wireless') continue;
      final saved = await _nmcli([
        '-t',
        '-g',
        '802-11-wireless.ssid',
        'connection',
        'show',
        f[0],
      ]);
      if (saved.trim() == ssid) {
        await _rememberStaticIp(ssid, f[0]);
        await _nmcli(['connection', 'delete', f[0]]);
      }
    }
  }

  Future<void> _rememberStaticIp(String ssid, String uuid) async {
    const keys = ['ipv4.method', 'ipv4.addresses', 'ipv4.gateway', 'ipv4.dns'];
    final out = await _nmcli([
      '-t',
      '-g',
      keys.join(','),
      'connection',
      'show',
      uuid,
    ]);
    final values = out.split('\n').map((v) => v.trim()).toList();
    if (values.first != 'manual') return;
    _staticIps[ssid] = [
      for (var i = 0; i < keys.length && i < values.length; i++)
        if (values[i].isNotEmpty) ...[keys[i], values[i]],
    ];
  }

  /// 有線 LAN の 802.1X 認証を設定する（[eap] が null なら 802.1X をやめる）
  Future<void> setWired8021x(NetworkDevice device, EapCredentials? eap) async {
    if (eap == null && device.connection.isEmpty) return;
    final connection = await _wiredConnection(device);
    if (eap == null) {
      final current = await _nmcli([
        '-t',
        '-g',
        '802-1x.eap',
        'connection',
        'show',
        connection,
      ]);
      if (current.trim().isEmpty) return;
      await _nmcli(['connection', 'modify', connection, 'remove', '802-1x']);
    } else {
      await _nmcli(['connection', 'modify', connection, ...eap.arguments]);
    }
    if (device.state != 'unavailable') {
      await _nmcli(['--wait', '30', 'connection', 'up', connection]);
    }
  }

  /// VPN（WireGuard）の接続の名前。インターフェース名にもなる（15文字まで）
  static const vpnName = 'onliposos-vpn';

  /// WireGuard の設定（.conf の中身）で VPN をつなぐ。[config] が null なら VPN を消す
  Future<void> setWireGuard(String? config) async {
    final saved = await _nmcli(['-t', '-f', 'NAME', 'connection', 'show']);
    if (saved.split('\n').any((line) => line.trim() == vpnName)) {
      await _nmcli(['connection', 'delete', vpnName]);
    }
    if (config == null) return;
    // nmcli はファイル名を接続の名前にする。鍵を含むので、自分だけが読める場所に置いてすぐ消す
    final dir = await Directory.systemTemp.createTemp('onliposos-vpn');
    final file = File('${dir.path}/$vpnName.conf');
    try {
      await file.writeAsString(config);
      if (!Platform.isWindows) {
        await Process.run('chmod', ['600', file.path]);
      }
      await _nmcli([
        'connection',
        'import',
        'type',
        'wireguard',
        'file',
        file.path,
      ]);
    } finally {
      await dir.delete(recursive: true);
    }
    await _nmcli([
      'connection',
      'modify',
      vpnName,
      'connection.autoconnect',
      'yes',
    ]);
    await _nmcli(['--wait', '30', 'connection', 'up', vpnName]);
  }

  /// VPN がつながっているか（設定がなければ null）
  Future<bool?> vpnConnected() async {
    final saved = await _nmcli(['-t', '-f', 'NAME', 'connection', 'show']);
    if (!saved.split('\n').any((line) => line.trim() == vpnName)) return null;
    final active = await _nmcli([
      '-t',
      '-f',
      'NAME',
      'connection',
      'show',
      '--active',
    ]);
    return active.split('\n').any((line) => line.trim() == vpnName);
  }

  Future<void> disconnect(NetworkDevice device) async {
    await _nmcli(['device', 'disconnect', device.name]);
  }

  /// IP の設定（DHCP / 固定）を変えて、つなぎ直す。Wi-Fi はつないでいるネットワークの設定を変える
  Future<void> setIp(NetworkDevice device, IpConfig config) async {
    final String connection;
    if (device.type == NetworkDeviceType.ethernet) {
      connection = await _wiredConnection(device);
    } else if (device.connection.isNotEmpty) {
      connection = device.connection;
    } else {
      throw const NetworkException('先に Wi-Fi につないでください。');
    }
    await _nmcli([
      'connection',
      'modify',
      connection,
      if (config.dhcp) ...[
        'ipv4.method',
        'auto',
        'ipv4.addresses',
        '',
        'ipv4.gateway',
        '',
        'ipv4.dns',
        '',
      ] else ...[
        'ipv4.method',
        'manual',
        'ipv4.addresses',
        '${config.address}/${config.prefix}',
        'ipv4.gateway',
        config.gateway,
        'ipv4.dns',
        config.dns.join(' '),
      ],
    ]);
    // ケーブルが抜けているときは、差したときに新しい設定でつながる
    if (device.state != 'unavailable') {
      await _nmcli(['--wait', '30', 'connection', 'up', connection]);
    }
  }
}

/// 有線の接続の設定の名前（ケーブルを差したことがなく設定がないときは作る）
extension on NetworkManagerClient {
  Future<String> _wiredConnection(NetworkDevice device) async {
    if (device.connection.isNotEmpty) return device.connection;
    final connection = 'onliposos-${device.name}';
    await _nmcli([
      'connection',
      'add',
      'type',
      'ethernet',
      'ifname',
      device.name,
      'con-name',
      connection,
    ]);
    return connection;
  }
}

/// IPv4 のアドレスとして正しいか
bool isIpv4(String text) {
  final parts = text.trim().split('.');
  if (parts.length != 4) return false;
  return parts.every((p) {
    final n = int.tryParse(p);
    return n != null && n >= 0 && n <= 255 && p == '$n';
  });
}
