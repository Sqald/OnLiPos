/// OnLiPosOS のインストール画面（USB 起動の「Install OnLiPosOS」）。指だけで操作できる。
///
/// ようこそ → ディスクを選ぶ → 確認 → 書き込み → 回復キー（TPM で暗号化したとき）→ 再起動
///
/// USB メモリにゼロタッチ設定ファイル（インストール）があるときは、（複数台のファイルなら端末IDを入力して）
/// 入れるディスクを確かめるだけの画面にする。設定ファイルはインストールした OS に渡し、最初の起動で
/// ネットワークの設定と端末の登録を自動で行う。
library;

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:onlipos/os/installer.dart';
import 'package:onlipos/os/onliposos.dart';
import 'package:onlipos/os/ztp/provision_file.dart';
import 'package:onlipos/os/ztp/provision_view.dart';
import 'package:onlipos/ui/app_header.dart';
import 'package:onlipos/ui/app_theme.dart';
import 'package:onlipos/ui/common.dart';

enum _Stage {
  welcome,
  ztpTerminal,
  ztpConfirm,
  disks,
  writing,
  recovery,
  done,
  failed,
}

class InstallerPage extends StatefulWidget {
  const InstallerPage({super.key, this.provision});

  /// ゼロタッチ設定ファイル（os.mode が install のもの）
  final ProvisionFile? provision;

  @override
  State<InstallerPage> createState() => _InstallerPageState();
}

class _InstallerPageState extends State<InstallerPage> {
  _Stage _stage = _Stage.welcome;
  InstallerInfo? _info;
  String? _loadError;
  final List<InstallDisk> _selected = [];

  /// 2台のディスクに同じ中身を持たせる（片方が壊れても動く）
  bool _mirror = false;
  InstallStep? _step;
  String? _recoveryKey;
  bool _recoveryNoted = false;
  String? _error;

  /// ゼロタッチ: 設定する端末
  ProvisionTerminal? _terminal;

  InstallerBackend get _backend => InstallerBackend.instance;

  ProvisionFile? get _provision => widget.provision;

  @override
  void initState() {
    super.initState();
    final provision = _provision;
    if (provision != null) {
      if (provision.needsTerminalId) {
        _stage = _Stage.ztpTerminal;
      } else {
        _terminal = provision.terminals.single;
        WidgetsBinding.instance.addPostFrameCallback(
          (_) => _loadDisks(stage: _Stage.ztpConfirm),
        );
      }
    }
  }

  /// 最初の画面（ゼロタッチではディスクの確認）
  void _restart() {
    if (_provision != null && _terminal != null) {
      _loadDisks(stage: _Stage.ztpConfirm);
    } else if (_provision != null) {
      setState(() => _stage = _Stage.ztpTerminal);
    } else {
      _loadDisks();
    }
  }

  Future<void> _loadDisks({_Stage stage = _Stage.disks}) async {
    setState(() {
      _stage = stage;
      _info = null;
      _loadError = null;
      _selected.clear();
      _mirror = false;
    });
    try {
      final info = await _backend.info();
      if (!mounted) return;
      setState(() {
        _info = info;
        if (info.disks.length == 1) _selected.add(info.disks.single);
      });
    } catch (e) {
      if (mounted) setState(() => _loadError = e.toString());
    }
  }

  Future<void> _install({bool quick = false}) async {
    if (!_ready) return;
    final disks = List<InstallDisk>.of(_selected);
    // ゼロタッチの確認画面からは、何か入っているディスクのときだけもう一度確かめる
    final ok =
        quick && disks.every((d) => d.isEmpty) ||
        await confirm(
          context,
          title: disks.length == 2
              ? '2台のディスクの中身をすべて消して書き込みますか？'
              : 'ディスクの中身をすべて消して書き込みますか？',
          message:
              '${disks.map((d) => '・${d.kindLabel} ${d.sizeLabel}  ${d.model}（${d.path}）\n'
                  '　いまの中身: ${d.contentsLabel}').join('\n')}\n\n'
              'Windows などのほかの OS や、保存してあるファイルはすべて消え、元に戻せません。',
          okLabel: '消して書き込む',
          danger: true,
        );
    if (!ok || !mounted) return;
    setState(() {
      _stage = _Stage.writing;
      _step = null;
      _recoveryKey = null;
      _error = null;
    });
    try {
      final provision = _provision;
      final terminal = _terminal;
      await for (final event in _backend.run(
        [for (final d in disks) d.path],
        provision: provision != null && terminal != null
            ? provision.forTerminal(terminal)
            : null,
      )) {
        if (!mounted) return;
        switch (event) {
          case InstallStep():
            setState(() => _step = event);
          case InstallRecoveryKey():
            _recoveryKey = event.key;
          case InstallDone():
            setState(
              () =>
                  _stage = _recoveryKey == null ? _Stage.done : _Stage.recovery,
            );
          case InstallFailed():
            setState(() {
              _stage = _Stage.failed;
              _error = event.message;
            });
        }
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _stage = _Stage.failed;
          _error = e.toString();
        });
      }
    }
  }

  Future<void> _power({required bool reboot}) async {
    final ok = reboot ? await OnLiPosOS.reboot() : await OnLiPosOS.powerOff();
    if (!ok && mounted) {
      showMessage(context, '操作できませんでした', MessageType.error);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: Scaffold(
        appBar: AppHeader(
          'OnLiPosOS のインストール',
          subtitle: switch (_stage) {
            _Stage.welcome => 'この PC をレジ専用の端末にします',
            _Stage.ztpTerminal => 'ゼロタッチ設定ファイルでインストールします',
            _Stage.ztpConfirm => 'ゼロタッチ設定ファイルでインストールします',
            _Stage.disks => '1. 書き込むディスクを選ぶ',
            _Stage.writing => '2. 書き込んでいます。電源を切らないでください',
            _Stage.recovery => '3. 回復キーを控える',
            _Stage.done => 'インストールが終わりました',
            _Stage.failed => 'インストールできませんでした',
          },
          showBack: false,
        ),
        body: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: switch (_stage) {
                _Stage.welcome => _welcome(),
                _Stage.ztpTerminal => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    ProvisionTerminalPrompt(
                      file: _provision!,
                      onSelected: (t) {
                        _terminal = t;
                        _loadDisks(stage: _Stage.ztpConfirm);
                      },
                    ),
                    const SizedBox(height: 16),
                    _powerButtons(),
                  ],
                ),
                _Stage.ztpConfirm => _ztpConfirm(),
                _Stage.disks => _disks(),
                _Stage.writing => _writing(),
                _Stage.recovery => _recovery(),
                _Stage.done => _done(),
                _Stage.failed => _failed(),
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _bigButton(
    String label,
    VoidCallback? onPressed, {
    IconData? icon,
    bool danger = false,
  }) => SizedBox(
    height: 64,
    width: double.infinity,
    child: ElevatedButton.icon(
      style: danger
          ? ElevatedButton.styleFrom(backgroundColor: AppColors.danger)
          : null,
      onPressed: onPressed,
      icon: Icon(icon ?? Icons.arrow_forward),
      label: Text(label, style: const TextStyle(fontSize: 20)),
    ),
  );

  Widget _powerButtons() => Row(
    children: [
      Expanded(
        child: SizedBox(
          height: 56,
          child: OutlinedButton.icon(
            onPressed: () => _power(reboot: false),
            icon: const Icon(Icons.power_settings_new),
            label: const Text('電源を切る'),
          ),
        ),
      ),
      const SizedBox(width: 12),
      Expanded(
        child: SizedBox(
          height: 56,
          child: OutlinedButton.icon(
            onPressed: () => _power(reboot: true),
            icon: const Icon(Icons.restart_alt),
            label: const Text('再起動'),
          ),
        ),
      ),
    ],
  );

  Widget _welcome() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Image.asset('assets/icon/icon.png', height: 96),
      const SizedBox(height: 24),
      const Text(
        'この PC に OnLiPosOS を入れます',
        textAlign: TextAlign.center,
        style: TextStyle(fontSize: 26, fontWeight: FontWeight.bold),
      ),
      const SizedBox(height: 16),
      const SectionCard(
        child: Text(
          '入れたあとは、電源を入れると OnLiPos だけが立ち上がる、レジ専用の PC になります。\n\n'
          '選んだディスクの中身（Windows などのほかの OS や、保存してあるファイル）は、すべて消えます。'
          '必要なものは先に保存してください。',
          style: TextStyle(fontSize: 16, height: 1.6),
        ),
      ),
      const SizedBox(height: 24),
      _bigButton('始める', _loadDisks),
      const SizedBox(height: 16),
      _powerButtons(),
    ],
  );

  Widget _disks() {
    final info = _info;
    if (_loadError != null) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          EmptyState(
            icon: Icons.error_outline,
            title: 'ディスクの一覧を読めませんでした',
            message: _loadError,
          ),
          _bigButton('もう一度読む', _loadDisks, icon: Icons.refresh),
        ],
      );
    }
    if (info == null) {
      return const Padding(
        padding: EdgeInsets.all(48),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (info.disks.isEmpty) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const EmptyState(
            icon: Icons.storage,
            title: '書き込めるディスクが見つかりません',
            message: '8 GB 以上の内蔵ディスクが必要です。起動に使っている USB メモリには書き込めません。',
          ),
          _bigButton('もう一度探す', _loadDisks, icon: Icons.refresh),
          const SizedBox(height: 16),
          _powerButtons(),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          'OnLiPosOS を入れるディスクを選んでください',
          style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 12),
        if (info.disks.length >= 2) ...[
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: _mirror,
            onChanged: (v) => setState(() {
              _mirror = v;
              if (!v && _selected.length > 1) {
                _selected.removeRange(1, _selected.length);
              }
            }),
            title: const Text('2台のディスクでミラーにする'),
            subtitle: const Text(
              '2台に同じ中身を書き込み、片方が壊れてももう片方で動き続けます。使える容量は小さい方のディスクと同じです',
            ),
          ),
          const SizedBox(height: 8),
        ],
        for (final disk in info.disks)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _diskCard(disk),
          ),
        if (_mirror && _selected.length == 2 && _sizeMismatch)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: _notice(
              '2台の大きさが違います。大きい方のディスクは ${formatBytes(_usableBytes)} だけ使います。',
              warning: true,
            ),
          ),
        const SizedBox(height: 8),
        _notice(
          info.tpm
              ? 'ディスクは暗号化し、起動するときは TPM（この PC の暗号の部品）で自動で開きます。'
                    'このあと表示する回復キーを控えてください。'
              : 'この PC には TPM（暗号の部品）が見つからないため、ディスクを暗号化せずに入れます。'
                    'BIOS/UEFI の設定で TPM（fTPM / PTT）を有効にできる場合は、有効にしてから入れ直すことをおすすめします。',
          warning: !info.tpm,
        ),
        const SizedBox(height: 20),
        _bigButton(
          '消して書き込む',
          _ready ? _install : null,
          icon: Icons.download,
          danger: true,
        ),
        const SizedBox(height: 12),
        SizedBox(
          height: 56,
          child: OutlinedButton(
            onPressed: _provision != null
                ? _restart
                : () => setState(() => _stage = _Stage.welcome),
            child: const Text('戻る'),
          ),
        ),
      ],
    );
  }

  /// ゼロタッチ: 入れるディスクを確かめるだけの画面（ディスクが複数あれば選ぶ）
  Widget _ztpConfirm() {
    final info = _info;
    final provision = _provision!;
    final terminal = _terminal!;
    if (_loadError != null || info == null || info.disks.isEmpty) {
      // 読み込み中・読めない・ディスクがないときは、ふつうの画面と同じ案内
      return _disks();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionCard(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '${terminal.name.isEmpty ? terminal.id : terminal.name}（端末ID: ${terminal.id}）',
                style: const TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                [
                  if (provision.storeName.isNotEmpty) provision.storeName,
                  if (provision.network.wifiSsid != null)
                    'Wi-Fi: ${provision.network.wifiSsid}',
                  if (provision.network.ipv4.manual) 'IP: ${terminal.address}',
                ].join('　'),
                style: const TextStyle(color: AppColors.secondary),
              ),
              const SizedBox(height: 8),
              const Text(
                'インストールしたあとの最初の起動で、ネットワークの設定と端末の登録を自動で行います。',
                style: TextStyle(height: 1.5),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        Text(
          info.disks.length == 1
              ? 'このディスクにインストールしてよいですか？'
              : 'インストールするディスクを選んでください',
          style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 12),
        for (final disk in info.disks)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: _diskCard(disk),
          ),
        _notice(
          info.tpm
              ? 'ディスクは暗号化し、TPM で自動で開きます。このあと表示する回復キーを控えてください。'
              : 'TPM が見つからないため、ディスクを暗号化せずに入れます。',
          warning: !info.tpm,
        ),
        const SizedBox(height: 20),
        _bigButton(
          _selected.isNotEmpty && !_selected.first.isEmpty
              ? '中身を消してインストールする'
              : 'インストールする',
          _ready ? () => _install(quick: true) : null,
          icon: Icons.download,
          danger: true,
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            if (provision.needsTerminalId) ...[
              Expanded(
                child: SizedBox(
                  height: 56,
                  child: OutlinedButton(
                    onPressed: () =>
                        setState(() => _stage = _Stage.ztpTerminal),
                    child: const Text('端末IDを入れ直す'),
                  ),
                ),
              ),
              const SizedBox(width: 12),
            ],
            Expanded(
              child: SizedBox(
                height: 56,
                child: OutlinedButton(
                  onPressed: _loadDisks,
                  child: const Text('詳しく設定する（ミラーなど）'),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        _powerButtons(),
      ],
    );
  }

  bool get _ready => _selected.length == (_mirror ? 2 : 1);

  int get _usableBytes =>
      _selected.map((d) => d.bytes).reduce((a, b) => a < b ? a : b);

  bool get _sizeMismatch {
    final sizes = _selected.map((d) => d.bytes).toList();
    return sizes.length == 2 &&
        (sizes[0] - sizes[1]).abs() >
            sizes.reduce((a, b) => a < b ? a : b) / 10;
  }

  void _toggle(InstallDisk disk) => setState(() {
    if (!_mirror) {
      _selected
        ..clear()
        ..add(disk);
    } else if (_selected.contains(disk)) {
      _selected.remove(disk);
    } else {
      // 3台目を選んだら、先に選んだ方を外す
      if (_selected.length == 2) _selected.removeAt(0);
      _selected.add(disk);
    }
  });

  Widget _diskCard(InstallDisk disk) {
    final selected = _selected.contains(disk);
    final order = _selected.indexOf(disk);
    return Material(
      color: selected ? AppColors.primarySoft : AppColors.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: selected ? AppColors.primary : AppColors.line,
          width: selected ? 2 : 1,
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _toggle(disk),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(
                _mirror
                    ? (selected
                          ? Icons.check_box
                          : Icons.check_box_outline_blank)
                    : (selected
                          ? Icons.radio_button_checked
                          : Icons.radio_button_unchecked),
                color: AppColors.primary,
              ),
              const SizedBox(width: 12),
              const Icon(Icons.storage, size: 32),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      [
                        '${disk.kindLabel}  ${disk.sizeLabel}',
                        if (_mirror && selected) '（${order + 1}台目）',
                      ].join(' '),
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    Text(
                      [
                        if (disk.model.isNotEmpty) disk.model,
                        disk.path,
                      ].join('  '),
                      style: const TextStyle(color: AppColors.muted),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'いまの中身: ${disk.contentsLabel}',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: disk.isEmpty
                            ? AppColors.secondary
                            : AppColors.danger,
                      ),
                    ),
                    for (final part in disk.parts.take(6))
                      Text(
                        '・${part.description}',
                        style: const TextStyle(
                          fontSize: 13,
                          color: AppColors.secondary,
                        ),
                      ),
                    if (disk.parts.length > 6)
                      Text(
                        '・ほか ${disk.parts.length - 6} 個',
                        style: const TextStyle(
                          fontSize: 13,
                          color: AppColors.secondary,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _notice(String text, {bool warning = false}) => Container(
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(
      color: warning ? AppColors.warningSoft : AppColors.primarySoft,
      borderRadius: BorderRadius.circular(10),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(
          warning ? Icons.warning_amber : Icons.lock_outline,
          color: warning ? AppColors.warning : AppColors.primary,
        ),
        const SizedBox(width: 10),
        Expanded(child: Text(text, style: const TextStyle(height: 1.5))),
      ],
    ),
  );

  Widget _writing() {
    final step = _step;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 24),
        Text(
          step?.label ?? '始めています',
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 24),
        LinearProgressIndicator(
          value: step == null ? null : (step.index - 1) / step.total,
          minHeight: 12,
          borderRadius: BorderRadius.circular(6),
        ),
        const SizedBox(height: 12),
        if (step != null)
          Text(
            '${step.index} / ${step.total}',
            textAlign: TextAlign.center,
            style: const TextStyle(color: AppColors.muted),
          ),
        const SizedBox(height: 24),
        _notice('終わるまで電源を切ったり、USB メモリを抜いたりしないでください。', warning: true),
      ],
    );
  }

  Widget _recovery() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Text(
        '回復キーを控えてください',
        style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
      ),
      const SizedBox(height: 12),
      const Text(
        'ディスクは暗号化され、起動するときは TPM が自動で開きます。'
        'BIOS の更新などで開けなくなったときは、次の回復キーを入力します。'
        '紙に書き写すか写真を撮り、端末とは別の場所に保管してください。',
        style: TextStyle(fontSize: 16, height: 1.6),
      ),
      const SizedBox(height: 20),
      Container(
        padding: const EdgeInsets.symmetric(vertical: 24, horizontal: 12),
        decoration: BoxDecoration(
          color: AppColors.surface,
          border: Border.all(color: AppColors.primary, width: 2),
          borderRadius: BorderRadius.circular(12),
        ),
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: SelectableText(
            _recoveryKey ?? '',
            style: const TextStyle(
              fontSize: 30,
              fontWeight: FontWeight.bold,
              letterSpacing: 1.5,
              fontFeatures: [FontFeature.tabularFigures()],
            ),
          ),
        ),
      ),
      const SizedBox(height: 12),
      _notice('この画面を閉じると、回復キーは二度と表示できません。', warning: true),
      const SizedBox(height: 12),
      CheckboxListTile(
        value: _recoveryNoted,
        onChanged: (v) => setState(() => _recoveryNoted = v ?? false),
        title: const Text('回復キーを控えました'),
        controlAffinity: ListTileControlAffinity.leading,
      ),
      const SizedBox(height: 12),
      _bigButton(
        '次へ',
        _recoveryNoted ? () => setState(() => _stage = _Stage.done) : null,
      ),
    ],
  );

  Widget _done() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      const Icon(Icons.check_circle, color: AppColors.success, size: 72),
      const SizedBox(height: 16),
      const Text(
        'インストールが終わりました',
        textAlign: TextAlign.center,
        style: TextStyle(fontSize: 26, fontWeight: FontWeight.bold),
      ),
      const SizedBox(height: 12),
      Text(
        _provision != null
            ? 'USB メモリを抜いてから再起動してください。再起動すると、ネットワークの設定と端末の登録が自動で始まります。'
            : 'USB メモリを抜いてから再起動してください。再起動すると OnLiPos が立ち上がります。',
        textAlign: TextAlign.center,
        style: const TextStyle(fontSize: 16, height: 1.6),
      ),
      const SizedBox(height: 24),
      _bigButton('再起動する', () => _power(reboot: true), icon: Icons.restart_alt),
      const SizedBox(height: 12),
      SizedBox(
        height: 56,
        child: OutlinedButton.icon(
          onPressed: () => _power(reboot: false),
          icon: const Icon(Icons.power_settings_new),
          label: const Text('電源を切る'),
        ),
      ),
    ],
  );

  Widget _failed() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      EmptyState(
        icon: Icons.error_outline,
        title: 'インストールできませんでした',
        message: '${_error ?? ''}\n\n詳しい記録: /var/log/onliposos-install.log',
      ),
      _bigButton('最初からやり直す', _restart, icon: Icons.refresh),
      const SizedBox(height: 16),
      _powerButtons(),
    ],
  );
}
