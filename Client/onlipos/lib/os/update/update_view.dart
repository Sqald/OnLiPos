/// OnLiPos Client だけを新しい版にする画面（設定 > ソフトウェアの更新）。
/// 更新しても、端末の登録・未送信の会計・設定は消えない。しくみは client_updater.dart を参照。
library;

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:onlipos/api/pos_api_client.dart';
import 'package:onlipos/os/onliposos.dart';
import 'package:onlipos/os/update/client_updater.dart';
import 'package:onlipos/os/update/update_manifest.dart';
import 'package:onlipos/ui/app_header.dart';
import 'package:onlipos/ui/app_theme.dart';
import 'package:onlipos/ui/common.dart';

class UpdateView extends StatefulWidget {
  const UpdateView({super.key});

  /// テストで差し替える
  @visibleForTesting
  static ClientUpdater Function() updaterFactory = () => ClientUpdater(
    currentVersion: PosApiClient.appVersion,
    osVersion: OnLiPosOS.version,
  );

  /// 切り替えたあと Client を終える（起動の仕組みが、新しい版で立ち上げ直す）。テストで差し替える
  @visibleForTesting
  static void Function() restart = () => exit(0);

  @override
  State<UpdateView> createState() => _UpdateViewState();
}

class _UpdateViewState extends State<UpdateView> {
  late final ClientUpdater _updater = UpdateView.updaterFactory();
  UpdateCheck? _result;
  String? _error;
  bool _checking = false;
  double? _progress;

  bool get _busy => _checking || _progress != null;

  Future<void> _check() async {
    setState(() {
      _checking = true;
      _error = null;
      _result = null;
    });
    try {
      final result = await _updater.check();
      if (mounted) setState(() => _result = result);
    } on UpdateException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      if (mounted) setState(() => _error = '更新を確認できません（${e.runtimeType}）');
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _install(UpdateCheck result) async {
    final asset = result.asset!;
    final ok = await confirm(
      context,
      title: '${asset.version} に更新しますか？',
      message:
          '更新が終わると、Client を自動で立ち上げ直します（数秒かかります）。\n'
          '端末の登録・未送信の会計・設定は消えません。',
      okLabel: '更新する',
    );
    if (!ok || !mounted) return;
    setState(() {
      _progress = 0;
      _error = null;
    });
    try {
      await _updater.install(
        result,
        onProgress: (received, total) {
          if (mounted) setState(() => _progress = received / total);
        },
      );
      if (!mounted) return;
      await _announceRestart('${asset.version} に更新しました。Client を立ち上げ直します。');
    } on UpdateException catch (e) {
      if (mounted) setState(() => _error = e.message);
    } catch (e) {
      if (mounted) setState(() => _error = '更新に失敗しました（${e.runtimeType}）');
    } finally {
      if (mounted) setState(() => _progress = null);
    }
  }

  Future<void> _rollback() async {
    final previous = _updater.previousVersion;
    final target = previous ?? 'OS に入っている版';
    final ok = await confirm(
      context,
      title: '$target に戻しますか？',
      message: '戻すと、Client を自動で立ち上げ直します。端末の登録・未送信の会計・設定は消えません。',
      okLabel: '戻す',
      danger: true,
    );
    if (!ok || !mounted) return;
    try {
      await _updater.rollback();
      if (!mounted) return;
      await _announceRestart('$target に戻しました。Client を立ち上げ直します。');
    } on UpdateException catch (e) {
      if (mounted) setState(() => _error = e.message);
    }
  }

  Future<void> _announceRestart(String message) async {
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('立ち上げ直します'),
        content: Text(message),
        actions: [
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('OK'),
          ),
        ],
      ),
    );
    UpdateView.restart();
  }

  @override
  Widget build(BuildContext context) {
    final installed = _updater.installedVersion;
    final bad = _updater.badVersions;
    return Scaffold(
      appBar: const AppHeader('ソフトウェアの更新'),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          SectionCard(
            title: 'いまの版',
            child: Column(
              children: [
                LabelValue('Client', PosApiClient.appVersion),
                if (OnLiPosOS.isRunning)
                  LabelValue('OnLiPosOS', OnLiPosOS.version),
                if (installed != null && installed != PosApiClient.appVersion)
                  LabelValue('次に立ち上げるとき使う版', installed),
                for (final v in bad)
                  LabelValue('使わない版（起動に失敗）', v, color: AppColors.danger),
              ],
            ),
          ),
          const SizedBox(height: 12),
          if (!OnLiPosOS.canUpdateClient)
            const SectionCard(
              title: '更新できません',
              child: Text(
                'お試し起動（保存なし）では、更新は再起動すると消えます。'
                '「save to USB」で起動するか、内蔵ディスクにインストールしてお使いください。',
              ),
            )
          else
            SectionCard(
              title: 'Client の更新',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'Client だけを新しい版にします。端末の登録・未送信の会計・設定は消えません。'
                    '更新のファイルは、署名を確かめてから取り込みます。',
                  ),
                  const SizedBox(height: 12),
                  if (_progress != null) ...[
                    LinearProgressIndicator(value: _progress),
                    const SizedBox(height: 8),
                    Text('ダウンロードしています… ${(_progress! * 100).floor()}%'),
                  ] else
                    Align(
                      alignment: Alignment.centerLeft,
                      child: ElevatedButton.icon(
                        onPressed: _busy ? null : _check,
                        icon: _checking
                            ? const SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : const Icon(Icons.system_update_alt),
                        label: const Text('更新を確認する'),
                      ),
                    ),
                  if (_error != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      _error!,
                      style: const TextStyle(color: AppColors.danger),
                    ),
                  ],
                  if (_result != null) ..._resultWidgets(_result!),
                ],
              ),
            ),
          if (OnLiPosOS.canUpdateClient && installed != null) ...[
            const SizedBox(height: 12),
            SectionCard(
              title: '戻す',
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    _updater.previousVersion != null
                        ? '更新前の版（${_updater.previousVersion}）に戻せます。'
                        : 'OS に入っている版に戻せます。',
                  ),
                  const SizedBox(height: 12),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton.icon(
                      onPressed: _busy ? null : _rollback,
                      icon: const Icon(Icons.history),
                      label: const Text('前の版に戻す'),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  List<Widget> _resultWidgets(UpdateCheck result) {
    final asset = result.asset;
    switch (result.status) {
      case UpdateStatus.upToDate:
        return [
          const SizedBox(height: 12),
          Text('最新です${asset == null ? '' : '（配布されている最新: ${asset.version}）'}。'),
        ];
      case UpdateStatus.needsNewerOs:
        return [
          const SizedBox(height: 12),
          Text(
            '新しい版 ${asset!.version} があります。この版には OnLiPosOS ${asset.minOs} '
            '以上が必要です（いまは ${OnLiPosOS.version}）。先に OS を新しくしてください。',
            style: const TextStyle(color: AppColors.warning),
          ),
        ];
      case UpdateStatus.available:
        return [
          const SizedBox(height: 12),
          Text(
            '新しい版 ${asset!.version} があります'
            '（${(asset.size / 1024 / 1024).toStringAsFixed(1)} MB）。',
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
          if (asset.notes.isNotEmpty) ...[
            const SizedBox(height: 4),
            Text(asset.notes),
          ],
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerLeft,
            child: ElevatedButton.icon(
              onPressed: _busy ? null : () => _install(result),
              icon: const Icon(Icons.download),
              label: const Text('ダウンロードして更新'),
            ),
          ),
        ];
    }
  }
}
