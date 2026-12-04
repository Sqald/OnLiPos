import 'package:material_ui/material_ui.dart';
import 'package:onlipos/settings/key_bindings_view.dart';
import 'package:onlipos/api/pos_api_client.dart';
import 'package:onlipos/ui/common.dart';
import 'package:onlipos/ui/licenses.dart';
import 'package:onlipos/ui/app_theme.dart';
import 'package:onlipos/ui/app_session.dart';
import 'package:onlipos/ui/app_header.dart';
import 'package:onlipos/customer_display/local_customer_display.dart';
import 'package:onlipos/operations/failed_sales_view.dart';
import 'package:onlipos/os/network_view.dart';
import 'package:onlipos/os/onliposos.dart';
import 'package:onlipos/os/update/update_view.dart';
import 'package:onlipos/sale/customer_display.dart';
import 'package:onlipos/sale/sale_extras_api.dart';
import 'package:onlipos/storage/secure_store.dart';

import '../login/login_top_view.dart';
import '../provisioning/provisioning_view.dart';
import '../sale/offline_sale_repository.dart';

/// 業務中に安全に実行できる範囲の設定画面。
///
/// - サーバーURLや端末IDなど、端末のひも付け自体を変更する操作はここからは行わず、
///   ログイン前画面の「サーバー設定」に限定することで、担当者レベルの誤操作を防ぎます。
/// - ここではマスタ再同期やログアウトなど、比較的リスクの低い操作のみ提供します。
class SettingsView extends StatefulWidget {
  const SettingsView({super.key});

  @override
  State<SettingsView> createState() => _SettingsViewState();
}

class _SettingsViewState extends State<SettingsView> {
  static const _storage = SecureStore();

  String? _storeName;
  String? _printerIp;
  int _offlinePendingCount = 0;
  int _offlineFailedCount = 0;
  bool _loading = true;
  bool _localDisplay = false;
  int _displayCount = 1;
  bool _browserDisplay = false;
  String? _browserDisplayUrl;

  @override
  void initState() {
    super.initState();
    _loadSettings();
  }

  // 端末情報(店舗名・プリンターIP)と未送信オフライン会計件数を読み込む
  Future<void> _loadSettings() async {
    final storeName = await _storage.read(key: 'StoreName');
    final printerIp = await _storage.read(key: 'PrinterIP');
    final offlineCount = await OfflineSaleRepository().getPendingCount();
    final failedCount = await OfflineSaleRepository().getFailedCount();
    final localDisplay = await LocalCustomerDisplay.isEnabled();
    final displayCount = await LocalCustomerDisplay.displayCount();
    final browserDisplay = await CustomerDisplay.isEnabled();
    if (!mounted) return;
    setState(() {
      _localDisplay = localDisplay;
      _displayCount = displayCount;
      _browserDisplay = browserDisplay;
      _storeName = storeName;
      _printerIp = printerIp;
      _offlinePendingCount = offlineCount;
      _offlineFailedCount = failedCount;
      _loading = false;
    });
  }

  // 確認したうえで業務を終え、ログイン画面へ戻る
  Future<void> _logout() async {
    final ok = await confirm(
      context,
      title: '業務を終わりますか？',
      message: 'ログイン画面に戻ります。レジを締めるときは、先に「レジ精算」を行ってください。',
      okLabel: '業務を終わる',
    );
    if (!ok || !mounted) return;

    // 端末認証情報（LoginToken, AccessUrl）は残し、従業員セッションのみ終了する。
    // これにより、一般担当者が誤って端末ひも付けを解除してしまうリスクを避けます。
    AppSession.instance.endBusiness();
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const LoginTopView()),
      (route) => false,
    );
  }

  Future<void> _setLocalDisplay(bool value) async {
    setState(() => _localDisplay = value);
    await LocalCustomerDisplay.setEnabled(value);
  }

  // ブラウザの客用表示を使うときは、開くURLを表示する
  Future<void> _setBrowserDisplay(bool value) async {
    setState(() => _browserDisplay = value);
    await CustomerDisplay.setEnabled(value);
    if (!value) return;
    try {
      final result = await SaleExtrasApi.customerDisplayUrl();
      if (!mounted) return;
      setState(() => _browserDisplayUrl = result['url']?.toString());
    } catch (_) {
      if (mounted) {
        showMessage(
          context,
          '客用表示のURLを取得できませんでした。通信を確認してください',
          MessageType.error,
        );
      }
    }
  }

  Future<void> _swapDisplays() async {
    final ok = await OnLiPosOS.swapDisplays();
    if (!mounted) return;
    showMessage(
      context,
      ok ? '画面を入れ替えました' : '画面を入れ替えられませんでした',
      ok ? MessageType.success : MessageType.error,
    );
  }

  // OnLiPosOS: 再起動・電源を切る
  Future<void> _power({required bool reboot}) async {
    final ok = await confirm(
      context,
      title: reboot ? '再起動しますか？' : '電源を切りますか？',
      message: 'レジを締めるときは、先に「レジ精算」を行ってください。',
      okLabel: reboot ? '再起動する' : '電源を切る',
      danger: true,
    );
    if (!ok) return;
    final done = reboot ? await OnLiPosOS.reboot() : await OnLiPosOS.powerOff();
    if (!done && mounted) {
      showMessage(context, '操作できませんでした。電源ボタンを押してください。', MessageType.error);
    }
  }

  // プロビジョニング画面を開き、マスタ再同期を行う
  void _openProvisioning() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (ctx) => ProvisioningPage(
          onFinished: () {
            // 設定画面からマスタ同期した場合は、スタックをメインメニューまで戻す。
            Navigator.of(ctx).popUntil((route) => route.isFirst);
          },
        ),
      ),
    );
  }

  // 端末の情報と、商品データの更新・業務終了のボタンを表示する
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: const AppHeader('設定'),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(20),
              children: [
                SectionCard(
                  title: 'この端末',
                  child: Column(
                    children: [
                      LabelValue('店舗', _storeName ?? '未取得'),
                      LabelValue('レシートプリンター', _printerIp ?? '未設定'),
                      LabelValue('アプリのバージョン', PosApiClient.appVersion),
                      if (OnLiPosOS.isRunning)
                        LabelValue(
                          'OS',
                          'OnLiPosOS ${OnLiPosOS.version}${OnLiPosOS.modeLabel.isEmpty ? '' : '（${OnLiPosOS.modeLabel}）'}',
                        ),
                      if (OnLiPosOS.isRunning)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.wifi),
                          title: const Text('ネットワークの設定'),
                          subtitle: const Text('Wi-Fi・有線 LAN（固定 IP）'),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => const NetworkView(),
                            ),
                          ),
                        ),
                      if (OnLiPosOS.isRunning)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(Icons.system_update_alt),
                          title: const Text('ソフトウェアの更新'),
                          subtitle: const Text(
                            'Client を新しい版にする（設定・会計のデータは消えません）',
                          ),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () => Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => const UpdateView(),
                            ),
                          ),
                        ),
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.keyboard_outlined),
                        title: const Text('キーの割り当て'),
                        subtitle: const Text('特殊キー・ファンクションキーに操作や商品を割り当てる'),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => const KeyBindingsView(),
                          ),
                        ),
                      ),
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.description_outlined),
                        title: const Text('ライセンス'),
                        subtitle: const Text('このアプリが使っているソフトウェアのライセンス'),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () => showAppLicenses(context),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                SectionCard(
                  title: '会計データの送信',
                  child: Column(
                    children: [
                      ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          _offlinePendingCount > 0
                              ? Icons.cloud_upload
                              : Icons.cloud_done,
                          color: _offlinePendingCount > 0
                              ? AppColors.warning
                              : AppColors.success,
                        ),
                        title: Text(
                          _offlinePendingCount > 0
                              ? '未送信の会計が$_offlinePendingCount件あります'
                              : 'すべて送信済みです',
                        ),
                        subtitle: _offlinePendingCount > 0
                            ? const Text('通信できるようになると自動で送信します')
                            : null,
                      ),
                      // サーバーに拒否されたオフライン会計（自動再送しない。端末内に保持）
                      if (_offlineFailedCount > 0)
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          leading: const Icon(
                            Icons.error,
                            color: AppColors.danger,
                          ),
                          title: Text('送信できなかった会計が$_offlineFailedCount件あります'),
                          subtitle: const Text('タップして内容を確認してください'),
                          trailing: const Icon(Icons.chevron_right),
                          onTap: () async {
                            await Navigator.of(context).push(
                              MaterialPageRoute(
                                builder: (_) => const FailedSalesView(),
                              ),
                            );
                            _loadSettings();
                          },
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                SectionCard(
                  title: '客用表示',
                  child: Column(
                    children: [
                      if (LocalCustomerDisplay.supported)
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          value: _localDisplay,
                          onChanged: _setLocalDisplay,
                          title: const Text('この端末につないだ2つ目の画面に出す'),
                          subtitle: Text(
                            _displayCount >= 2
                                ? '画面が$_displayCount台つながっています。レジの画面ではない方に全画面で出します'
                                : '2つ目の画面がつながっていません。つなぐと、次に起動したときから出ます',
                          ),
                        ),
                      if (OnLiPosOS.isRunning && _displayCount >= 2)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: OutlinedButton.icon(
                            onPressed: _swapDisplays,
                            icon: const Icon(Icons.swap_horiz),
                            label: const Text('レジと客用表示の画面を入れ替える'),
                          ),
                        ),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        value: _browserDisplay,
                        onChanged: _setBrowserDisplay,
                        title: const Text('ほかの端末のブラウザに出す'),
                        subtitle: _browserDisplay && _browserDisplayUrl != null
                            ? SelectableText(
                                'このURLをタブレットなどで開いてください: $_browserDisplayUrl',
                              )
                            : const Text('タブレットなどのブラウザで、お客様に合計金額を見せられます'),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                SectionCard(
                  title: '操作',
                  child: Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    children: [
                      ElevatedButton.icon(
                        onPressed: _openProvisioning,
                        icon: const Icon(Icons.sync),
                        label: const Text('商品データを更新'),
                      ),
                      OutlinedButton.icon(
                        onPressed: _logout,
                        icon: const Icon(Icons.logout),
                        label: const Text('業務を終わる'),
                      ),
                      if (OnLiPosOS.isRunning) ...[
                        OutlinedButton.icon(
                          onPressed: () => _power(reboot: true),
                          icon: const Icon(Icons.restart_alt),
                          label: const Text('再起動'),
                        ),
                        OutlinedButton.icon(
                          onPressed: () => _power(reboot: false),
                          icon: const Icon(Icons.power_settings_new),
                          label: const Text('電源を切る'),
                        ),
                      ],
                    ],
                  ),
                ),
              ],
            ),
    );
  }
}
