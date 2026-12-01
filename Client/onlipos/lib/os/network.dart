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
      if (hidden) ...['802-11-wireless.hidden', 'yes'],
      if (password.isNotEmpty) ...[
        'wifi-sec.key-mgmt',
        keyManagement(security),
        'wifi-sec.psk',
        password,
      ],
    ]);
    try {
      await _nmcli(['--wait', '30', 'connection', 'up', name]);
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
        await _nmcli(['connection', 'delete', f[0]]);
      }
    }
  }

  Future<void> disconnect(NetworkDevice device) async {
    await _nmcli(['device', 'disconnect', device.name]);
  }

  /// 有線の IP の設定（DHCP / 固定）を変えて、つなぎ直す
  Future<void> setWiredIp(NetworkDevice device, IpConfig config) async {
    var connection = device.connection;
    if (connection.isEmpty) {
      // ケーブルを差したことがなく接続の設定がないときは作る
      connection = 'onliposos-${device.name}';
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

/// IPv4 のアドレスとして正しいか
bool isIpv4(String text) {
  final parts = text.trim().split('.');
  if (parts.length != 4) return false;
  return parts.every((p) {
    final n = int.tryParse(p);
    return n != null && n >= 0 && n <= 255 && p == '$n';
  });
}
