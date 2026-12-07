/// OnLiPosOS のネットワークの設定画面（有線 LAN の DHCP / 固定 IP、Wi-Fi）。
/// 初期設定の画面と設定の画面から開く。文字は画面キーボード（⌨）でも入れられる。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:onlipos/os/network.dart';
import 'package:onlipos/os/onliposos.dart';
import 'package:onlipos/ui/app_header.dart';
import 'package:onlipos/ui/app_theme.dart';
import 'package:onlipos/ui/common.dart';
import 'package:onlipos/ui/screen_keyboard.dart';
import 'package:onlipos/ui/text_entry.dart';

class NetworkView extends StatefulWidget {
  const NetworkView({super.key});

  @override
  State<NetworkView> createState() => _NetworkViewState();
}

class _NetworkViewState extends State<NetworkView> {
  NetworkManagerClient get _nm => NetworkManagerClient.instance;

  List<NetworkDevice>? _devices;
  final Map<String, IpConfig> _ips = {};
  List<WifiNetwork>? _wifi;
  bool? _vpn;
  String? _error;
  bool _scanning = false;
  String? _busy;
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _load(scan: true);
    // つながった・ケーブルを抜いたなどを表示に反映する
    _timer = Timer.periodic(const Duration(seconds: 5), (_) => _load());
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  Future<void> _load({bool scan = false}) async {
    try {
      final devices = await _nm.devices();
      final ips = <String, IpConfig>{};
      for (final d in devices) {
        ips[d.name] = await _nm.currentIp(d);
      }
      bool? vpn;
      try {
        vpn = await _nm.vpnConnected();
      } catch (_) {
        vpn = null;
      }
      if (!mounted) return;
      setState(() {
        _vpn = vpn;
        _devices = devices;
        _ips
          ..clear()
          ..addAll(ips);
        _error = null;
      });
      if (scan && devices.any((d) => d.type == NetworkDeviceType.wifi)) {
        await _scan();
      }
    } catch (e) {
      if (mounted) setState(() => _error = e.toString());
    }
  }

  Future<void> _scan() async {
    if (_scanning) return;
    setState(() => _scanning = true);
    try {
      final list = await _nm.wifiNetworks();
      if (mounted) setState(() => _wifi = list);
    } catch (e) {
      if (mounted) showMessage(context, e.toString(), MessageType.error);
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  Future<void> _run(String label, Future<void> Function() action) async {
    setState(() => _busy = label);
    try {
      await action();
      if (mounted) showMessage(context, '$labelました', MessageType.success);
    } catch (e) {
      if (mounted) showMessage(context, e.toString(), MessageType.error);
    } finally {
      if (mounted) setState(() => _busy = null);
      await _load();
    }
  }

  Future<void> _connectWifi(WifiNetwork network) async {
    // 802.1X（企業向け）のネットワークは、ユーザー名とパスワードでつなぐ
    if (network.security.contains('802.1X')) {
      final eap = await _askEap(network.ssid);
      if (eap == null) return;
      await _run(
        '「${network.ssid}」につなぎ',
        () => _nm.connectWifi(network.ssid, eap: eap),
      );
      await _scan();
      return;
    }
    String password = '';
    if (network.secured) {
      final entered = await _askWifi(ssid: network.ssid);
      if (entered == null) return;
      password = entered.password;
    }
    await _run(
      '「${network.ssid}」につなぎ',
      () => _nm.connectWifi(
        network.ssid,
        password: password,
        security: network.security,
      ),
    );
    await _scan();
  }

  Future<void> _connectHidden() async {
    final entered = await _askWifi();
    if (entered == null) return;
    await _run(
      '「${entered.ssid}」につなぎ',
      () => _nm.connectWifi(
        entered.ssid,
        password: entered.password,
        hidden: true,
      ),
    );
  }

  /// 802.1X のユーザー名・パスワード・方式を聞く
  Future<EapCredentials?> _askEap(String ssid) {
    final identity = TextEditingController();
    final password = TextEditingController();
    var method = 'peap';
    return showDialog<EapCredentials>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialog) {
          void submit() {
            if (identity.text.trim().isEmpty || password.text.isEmpty) return;
            Navigator.pop(
              ctx,
              EapCredentials(
                method: method,
                identity: identity.text.trim(),
                password: password.text,
              ),
            );
          }

          return AlertDialog(
            title: Text('「$ssid」につなぐ（802.1X）'),
            content: SizedBox(
              width: 420,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SegmentedButton<String>(
                    segments: const [
                      ButtonSegment(value: 'peap', label: Text('PEAP')),
                      ButtonSegment(value: 'ttls', label: Text('TTLS')),
                    ],
                    selected: {method},
                    onSelectionChanged: (v) =>
                        setDialog(() => method = v.first),
                  ),
                  const SizedBox(height: 12),
                  TextEntry(
                    controller: identity,
                    decoration: const InputDecoration(labelText: 'ユーザー名'),
                    allowKana: false,
                    keyboardLayout: ScreenKeyboardLayout.alphabet,
                    textInputAction: TextInputAction.next,
                  ),
                  const SizedBox(height: 12),
                  TextEntry(
                    controller: password,
                    obscureText: true,
                    decoration: const InputDecoration(labelText: 'パスワード'),
                    allowKana: false,
                    keyboardLayout: ScreenKeyboardLayout.alphabet,
                    onSubmitted: (_) => submit(),
                  ),
                ],
              ),
            ),
            actions: [
              OutlinedButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('やめる'),
              ),
              ElevatedButton(onPressed: submit, child: const Text('つなぐ')),
            ],
          );
        },
      ),
    );
  }

  /// パスワード（と、一覧にないネットワークなら名前）を聞く
  Future<({String ssid, String password})?> _askWifi({String? ssid}) {
    final ssidController = TextEditingController(text: ssid ?? '');
    final passwordController = TextEditingController();
    return showDialog<({String ssid, String password})>(
      context: context,
      builder: (ctx) {
        void submit() {
          final name = ssidController.text.trim();
          if (name.isEmpty) return;
          Navigator.pop(ctx, (ssid: name, password: passwordController.text));
        }

        return AlertDialog(
          title: Text(ssid == null ? '一覧にないネットワークにつなぐ' : '「$ssid」につなぐ'),
          content: SizedBox(
            width: 420,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (ssid == null) ...[
                  TextEntry(
                    controller: ssidController,
                    decoration: const InputDecoration(
                      labelText: 'ネットワークの名前（SSID）',
                    ),
                    allowKana: false,
                    keyboardLayout: ScreenKeyboardLayout.alphabet,
                    textInputAction: TextInputAction.next,
                  ),
                  const SizedBox(height: 12),
                ],
                TextEntry(
                  controller: passwordController,
                  autofocus: ssid != null,
                  obscureText: true,
                  decoration: InputDecoration(
                    labelText: ssid == null ? 'パスワード（なければ空のまま）' : 'パスワード',
                  ),
                  allowKana: false,
                  keyboardLayout: ScreenKeyboardLayout.alphabet,
                  onSubmitted: (_) => submit(),
                ),
              ],
            ),
          ),
          actions: [
            OutlinedButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('やめる'),
            ),
            ElevatedButton(onPressed: submit, child: const Text('つなぐ')),
          ],
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final devices = _devices;
    return Scaffold(
      appBar: AppHeader(
        'ネットワークの設定',
        subtitle: OnLiPosOS.isLive ? 'お試し中は、再起動すると設定が消えます' : null,
        actions: [
          IconButton(
            tooltip: '読み直す',
            onPressed: _busy == null ? () => _load(scan: true) : null,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: devices == null
          ? (_error != null
                ? EmptyState(
                    icon: Icons.wifi_off,
                    title: 'ネットワークの状態を読めません',
                    message: _error,
                  )
                : const Center(child: CircularProgressIndicator()))
          : ListView(
              padding: const EdgeInsets.all(20),
              children: [
                if (_busy != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: Row(
                      children: [
                        const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                        const SizedBox(width: 12),
                        Text('$_busyています…'),
                      ],
                    ),
                  ),
                if (devices.isEmpty)
                  const EmptyState(
                    icon: Icons.settings_ethernet,
                    title: 'ネットワークの機器が見つかりません',
                  ),
                for (final d in devices.where(
                  (d) => d.type == NetworkDeviceType.ethernet,
                )) ...[
                  _IpCard(
                    key: ValueKey('wired-${d.name}'),
                    device: d,
                    ip: _ips[d.name] ?? const IpConfig(),
                    enabled: _busy == null,
                    onSave: (config) => _run(
                      config.dhcp ? '自動（DHCP）に設定し' : '固定 IP に設定し',
                      () => _nm.setIp(d, config),
                    ),
                  ),
                  const SizedBox(height: 16),
                ],
                for (final d in devices.where(
                  (d) => d.type == NetworkDeviceType.wifi,
                )) ...[
                  _wifiCard(d),
                  const SizedBox(height: 16),
                  // 固定 IP は、つないでいる Wi-Fi の設定として持つ
                  if (d.connected) ...[
                    _IpCard(
                      key: ValueKey('wifi-ip-${d.name}-${d.connection}'),
                      device: d,
                      ip: _ips[d.name] ?? const IpConfig(),
                      enabled: _busy == null,
                      onSave: (config) => _run(
                        config.dhcp ? '自動（DHCP）に設定し' : '固定 IP に設定し',
                        () => _nm.setIp(d, config),
                      ),
                    ),
                    const SizedBox(height: 16),
                  ],
                ],
                if (_vpn != null)
                  SectionCard(
                    title: 'VPN（管理画面の「端末の一括設定」から配られたもの）',
                    child: Row(
                      children: [
                        Icon(
                          _vpn! ? Icons.vpn_lock : Icons.vpn_key_off,
                          color: _vpn! ? AppColors.success : AppColors.warning,
                        ),
                        const SizedBox(width: 8),
                        Text(_vpn! ? 'つながっています' : 'つながっていません'),
                      ],
                    ),
                  ),
              ],
            ),
    );
  }

  Widget _status(NetworkDevice device, IpConfig? ip) => Row(
    children: [
      Icon(
        device.connected ? Icons.check_circle : Icons.remove_circle_outline,
        color: device.connected ? AppColors.success : AppColors.muted,
        size: 20,
      ),
      const SizedBox(width: 8),
      Expanded(
        child: Text(
          [
            device.stateLabel,
            if (device.connected && ip != null && ip.address.isNotEmpty)
              'IP ${ip.address}',
          ].join('　'),
        ),
      ),
    ],
  );

  Widget _wifiCard(NetworkDevice device) {
    final wifi = _wifi;
    return SectionCard(
      title: 'Wi-Fi（${device.name}）',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _status(device, _ips[device.name]),
          if (device.connected)
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                onPressed: _busy == null
                    ? () => _run('切断し', () => _nm.disconnect(device))
                    : null,
                icon: const Icon(Icons.link_off),
                label: Text('「${device.connection}」から切断する'),
              ),
            ),
          const Divider(height: 24),
          Row(
            children: [
              const Expanded(
                child: Text(
                  '近くのネットワーク',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
              if (_scanning)
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else
                TextButton.icon(
                  onPressed: _busy == null ? _scan : null,
                  icon: const Icon(Icons.wifi_find),
                  label: const Text('探し直す'),
                ),
            ],
          ),
          if (wifi == null && !_scanning)
            const Padding(
              padding: EdgeInsets.all(12),
              child: Text('「探し直す」を押してください'),
            ),
          if (wifi != null && wifi.isEmpty)
            const Padding(
              padding: EdgeInsets.all(12),
              child: Text('ネットワークが見つかりません'),
            ),
          for (final n in wifi ?? const <WifiNetwork>[])
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                n.signal >= 70
                    ? Icons.wifi
                    : n.signal >= 40
                    ? Icons.wifi_2_bar
                    : Icons.wifi_1_bar,
                color: n.inUse ? AppColors.primary : AppColors.secondary,
              ),
              title: Text(n.ssid, overflow: TextOverflow.ellipsis),
              subtitle: Text(
                [
                  if (n.inUse) 'つながっています',
                  n.secured ? 'パスワードあり' : 'パスワードなし',
                ].join('・'),
              ),
              trailing: n.inUse
                  ? const Icon(Icons.check, color: AppColors.success)
                  : Icon(n.secured ? Icons.lock_outline : Icons.lock_open),
              onTap: n.inUse || _busy != null ? null : () => _connectWifi(n),
            ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton.icon(
              onPressed: _busy == null ? _connectHidden : null,
              icon: const Icon(Icons.add),
              label: const Text('一覧にないネットワークにつなぐ'),
            ),
          ),
        ],
      ),
    );
  }
}

/// 有線 LAN と Wi-Fi の IP の設定（DHCP / 固定 IP）
class _IpCard extends StatefulWidget {
  const _IpCard({
    super.key,
    required this.device,
    required this.ip,
    required this.enabled,
    required this.onSave,
  });

  final NetworkDevice device;
  final IpConfig ip;
  final bool enabled;
  final Future<void> Function(IpConfig config) onSave;

  @override
  State<_IpCard> createState() => _IpCardState();
}

class _IpCardState extends State<_IpCard> {
  late bool _dhcp = widget.ip.dhcp;
  late final _address = TextEditingController(text: widget.ip.address);
  late final _prefix = TextEditingController(text: '${widget.ip.prefix}');
  late final _gateway = TextEditingController(text: widget.ip.gateway);
  late final _dns = TextEditingController(text: widget.ip.dns.join(' '));
  bool _edited = false;

  @override
  void didUpdateWidget(_IpCard old) {
    super.didUpdateWidget(old);
    // 入力中は書き換えない（5秒ごとの読み直しで消えないように）
    if (!_edited) {
      _dhcp = widget.ip.dhcp;
      _address.text = widget.ip.address;
      _prefix.text = '${widget.ip.prefix}';
      _gateway.text = widget.ip.gateway;
      _dns.text = widget.ip.dns.join(' ');
    }
  }

  @override
  void dispose() {
    for (final c in [_address, _prefix, _gateway, _dns]) {
      c.dispose();
    }
    super.dispose();
  }

  String? _validate() {
    if (_dhcp) return null;
    if (!isIpv4(_address.text)) return 'IP アドレスが正しくありません（例: 192.168.1.50）';
    final prefix = int.tryParse(_prefix.text.trim());
    if (prefix == null || prefix < 1 || prefix > 32) {
      return 'プレフィックス長は 1〜32 で入れてください（255.255.255.0 なら 24）';
    }
    if (_gateway.text.trim().isNotEmpty && !isIpv4(_gateway.text)) {
      return 'ゲートウェイが正しくありません';
    }
    final dns = _dnsList();
    if (dns.any((d) => !isIpv4(d))) return 'DNS が正しくありません';
    return null;
  }

  List<String> _dnsList() =>
      _dns.text.split(RegExp(r'[\s,、]+')).where((s) => s.isNotEmpty).toList();

  Future<void> _save() async {
    final error = _validate();
    if (error != null) {
      showMessage(context, error, MessageType.error);
      return;
    }
    await widget.onSave(
      IpConfig(
        dhcp: _dhcp,
        address: _address.text.trim(),
        prefix: int.tryParse(_prefix.text.trim()) ?? 24,
        gateway: _gateway.text.trim(),
        dns: _dnsList(),
      ),
    );
    if (mounted) setState(() => _edited = false);
  }

  Widget _field(TextEditingController c, String label, {String? hint}) =>
      TextEntry(
        controller: c,
        decoration: InputDecoration(labelText: label, hintText: hint),
        allowKana: false,
        keyboardLayout: ScreenKeyboardLayout.alphabet,
        onChanged: (_) => _edited = true,
      );

  @override
  Widget build(BuildContext context) {
    final device = widget.device;
    return SectionCard(
      title: device.type == NetworkDeviceType.ethernet
          ? '有線 LAN（${device.name}）'
          : 'Wi-Fi の IP アドレス（${device.name}）',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Icon(
                device.connected
                    ? Icons.check_circle
                    : Icons.remove_circle_outline,
                color: device.connected ? AppColors.success : AppColors.muted,
                size: 20,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  [
                    device.stateLabel,
                    if (device.connected && widget.ip.address.isNotEmpty)
                      'IP ${widget.ip.address}',
                  ].join('　'),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          RadioGroup<bool>(
            groupValue: _dhcp,
            onChanged: (v) => setState(() {
              _dhcp = v ?? true;
              _edited = true;
            }),
            child: const Column(
              children: [
                RadioListTile<bool>(
                  contentPadding: EdgeInsets.zero,
                  value: true,
                  title: Text('自動（DHCP）'),
                  subtitle: Text('ふつうはこちら。ルーターがアドレスを割り当てます'),
                ),
                RadioListTile<bool>(
                  contentPadding: EdgeInsets.zero,
                  value: false,
                  title: Text('固定 IP'),
                  subtitle: Text('アドレスを決めて使うとき'),
                ),
              ],
            ),
          ),
          if (!_dhcp) ...[
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  flex: 3,
                  child: _field(_address, 'IP アドレス', hint: '192.168.1.50'),
                ),
                const SizedBox(width: 12),
                Expanded(child: _field(_prefix, 'プレフィックス長', hint: '24')),
              ],
            ),
            const SizedBox(height: 12),
            _field(_gateway, 'ゲートウェイ', hint: '192.168.1.1'),
            const SizedBox(height: 12),
            _field(_dns, 'DNS（空白で区切って複数）', hint: '192.168.1.1 8.8.8.8'),
          ],
          const SizedBox(height: 16),
          Align(
            alignment: Alignment.centerRight,
            child: ElevatedButton.icon(
              onPressed: widget.enabled ? _save : null,
              icon: const Icon(Icons.save),
              label: const Text('この設定でつなぎ直す'),
            ),
          ),
        ],
      ),
    );
  }
}
