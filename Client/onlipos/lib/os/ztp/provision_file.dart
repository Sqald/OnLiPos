/// ゼロタッチ設定ファイル（管理画面の「ゼロタッチ設定ファイル」で作る onlipos-provision.json）。
///
/// OnLiPosOS の USB メモリの「ONLIPOS-CFG」（Raspberry Pi は SD カードの「ONLIPOS-FW」）に置くと、
/// OS の `onliposos-provision` が `/run/onliposos/provision.json` に写し、Client がネットワークの設定と
/// 端末の登録を自動で行う。インストールしたときは、インストーラーがその端末の分だけを
/// Client のデータの場所（`provision.json`）に入れる。
///
/// 端末ごとに使い捨ての登録コードが入る。複数台のファイルは、最初に端末IDを入力してその端末の分を使う。
library;

import 'dart:convert';

class ProvisionFormatException implements Exception {
  const ProvisionFormatException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// 1台分（端末ID・名前・登録コード・固定 IP のときのアドレス）
class ProvisionTerminal {
  const ProvisionTerminal({
    required this.id,
    required this.name,
    required this.code,
    this.address = '',
    this.raw = const {},
  });

  factory ProvisionTerminal.fromJson(Map<String, dynamic> json) =>
      ProvisionTerminal(
        id: '${json['id'] ?? ''}',
        name: '${json['name'] ?? ''}',
        code: '${json['code'] ?? ''}',
        address: '${json['address'] ?? ''}',
        raw: json,
      );

  final String id;
  final String name;
  final String code;

  /// 固定 IP のときのこの端末のアドレス
  final String address;
  final Map<String, dynamic> raw;
}

/// 固定 IP にするときの設定
class ProvisionIpv4 {
  const ProvisionIpv4({
    this.wifi = false,
    this.manual = false,
    this.prefix = 24,
    this.gateway = '',
    this.dns = const [],
  });

  factory ProvisionIpv4.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const ProvisionIpv4();
    return ProvisionIpv4(
      wifi: json['interface'] == 'wifi',
      manual: json['method'] == 'manual',
      prefix: (json['prefix'] as num?)?.toInt() ?? 24,
      gateway: '${json['gateway'] ?? ''}',
      dns: [for (final d in (json['dns'] as List? ?? const [])) '$d'],
    );
  }

  /// 固定にする接続が Wi-Fi か（false なら有線 LAN）
  final bool wifi;
  final bool manual;
  final int prefix;
  final String gateway;
  final List<String> dns;
}

class ProvisionNetwork {
  const ProvisionNetwork({
    this.wifi,
    this.eap,
    this.wired8021x = false,
    this.ipv4 = const ProvisionIpv4(),
  });

  factory ProvisionNetwork.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const ProvisionNetwork();
    final wifi = json['wifi'];
    final eap = json['eap'];
    return ProvisionNetwork(
      wifi: wifi is Map<String, dynamic> && '${wifi['ssid'] ?? ''}'.isNotEmpty
          ? wifi
          : null,
      eap: eap is Map<String, dynamic> ? eap : null,
      wired8021x: json['wired_8021x'] == true,
      ipv4: ProvisionIpv4.fromJson(json['ipv4'] as Map<String, dynamic>?),
    );
  }

  /// ssid / security（open・psk・eap）/ password / hidden
  final Map<String, dynamic>? wifi;

  /// 802.1X の method / identity / password など
  final Map<String, dynamic>? eap;
  final bool wired8021x;
  final ProvisionIpv4 ipv4;

  String? get wifiSsid => wifi == null ? null : '${wifi!['ssid']}';
}

class ProvisionFile {
  const ProvisionFile({
    required this.server,
    required this.account,
    required this.storeId,
    required this.storeName,
    required this.terminals,
    this.osMode,
    this.expiresAt,
    this.network = const ProvisionNetwork(),
    this.raw = const {},
  });

  static const format = 'onlipos-provision';

  /// 読める形式の版（これより新しい版のファイルは読まない）
  static const supportedVersion = 1;

  /// JSON を読む。形式が違うときは [ProvisionFormatException]
  factory ProvisionFile.parse(String text) {
    final Object? json;
    try {
      json = jsonDecode(text);
    } on FormatException {
      throw const ProvisionFormatException('設定ファイルを読めません（JSON ではありません）。');
    }
    if (json is! Map<String, dynamic> || json['format'] != format) {
      throw const ProvisionFormatException('OnLiPos のゼロタッチ設定ファイルではありません。');
    }
    final version = (json['version'] as num?)?.toInt() ?? 0;
    if (version < 1 || version > supportedVersion) {
      throw const ProvisionFormatException(
        'この設定ファイルは新しい形式です。OnLiPos を新しくしてから使ってください。',
      );
    }
    final server = '${json['server'] ?? ''}'.trim();
    final uri = Uri.tryParse(server);
    if (uri == null ||
        !uri.hasAuthority ||
        (uri.scheme != 'https' && uri.scheme != 'http')) {
      throw const ProvisionFormatException('設定ファイルの接続先が正しくありません。');
    }
    final terminals = [
      for (final t in (json['terminals'] as List? ?? const []))
        if (t is Map<String, dynamic>) ProvisionTerminal.fromJson(t),
    ];
    if (terminals.isEmpty ||
        terminals.any((t) => t.id.isEmpty || t.code.isEmpty)) {
      throw const ProvisionFormatException('設定ファイルに端末の情報がありません。');
    }
    final store = json['store'];
    final os = json['os'];
    final mode = os is Map ? os['mode'] : null;
    return ProvisionFile(
      server: server,
      account: '${json['account'] ?? ''}',
      storeId: store is Map ? '${store['id'] ?? ''}' : '',
      storeName: store is Map ? '${store['name'] ?? ''}' : '',
      terminals: terminals,
      osMode: mode is String && const {'install', 'persistent'}.contains(mode)
          ? mode
          : null,
      expiresAt: DateTime.tryParse('${json['expires_at'] ?? ''}'),
      network: ProvisionNetwork.fromJson(
        json['network'] as Map<String, dynamic>?,
      ),
      raw: json,
    );
  }

  final String server;
  final String account;
  final String storeId;
  final String storeName;
  final List<ProvisionTerminal> terminals;

  /// install（インストールする）/ persistent（USB に保存して使う）/ null（指定なし）
  final String? osMode;
  final DateTime? expiresAt;
  final ProvisionNetwork network;
  final Map<String, dynamic> raw;

  /// 複数台のファイルは、最初に端末IDを入力する
  bool get needsTerminalId => terminals.length > 1;

  /// 端末ID（大文字・小文字は区別しない）の端末。なければ null
  ProvisionTerminal? terminal(String id) {
    final key = id.trim().toLowerCase();
    for (final t in terminals) {
      if (t.id.toLowerCase() == key) return t;
    }
    return null;
  }

  /// その端末の分だけにした設定ファイル（インストールした OS に渡す）
  String forTerminal(ProvisionTerminal terminal) => jsonEncode({
    ...raw,
    'terminals': [terminal.raw],
  });
}
