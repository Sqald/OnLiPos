/// ゼロタッチ設定ファイルでの自動登録の画面（OnLiPosOS）。
///
/// （複数台のファイルなら）端末IDを入力 → ネットワークの設定 → サーバーにつなぐ → 端末を登録
/// → 端末の設定・商品の取り込み（ProvisioningPage）。うまくいかないときは、やり直す・ネットワークの設定・
/// 手動の初期設定を選べる。
library;

import 'package:material_ui/material_ui.dart';
import 'package:onlipos/api/pos_api_client.dart';
import 'package:onlipos/os/network_view.dart';
import 'package:onlipos/os/ztp/provision_file.dart';
import 'package:onlipos/os/ztp/provisioner.dart';
import 'package:onlipos/provisioning/provisioning_view.dart';
import 'package:onlipos/setup/setup_view.dart';
import 'package:onlipos/ui/app_header.dart';
import 'package:onlipos/ui/app_theme.dart';
import 'package:onlipos/ui/common.dart';
import 'package:onlipos/ui/screen_keyboard.dart';
import 'package:onlipos/ui/text_entry.dart';

class ProvisionPage extends StatefulWidget {
  const ProvisionPage({super.key, required this.found, this.provisioner});

  final ProvisionFound found;

  /// テストで差し替える
  final Provisioner? provisioner;

  @override
  State<ProvisionPage> createState() => _ProvisionPageState();
}

class _ProvisionPageState extends State<ProvisionPage> {
  ProvisionTerminal? _terminal;
  ProvisionStep? _step;
  bool _running = false;
  String? _error;
  List<String> _warnings = const [];

  ProvisionFile? get _file => widget.found.file;

  @override
  void initState() {
    super.initState();
    final file = _file;
    if (file != null && !file.needsTerminalId) {
      _terminal = file.terminals.single;
      WidgetsBinding.instance.addPostFrameCallback((_) => _start());
    }
  }

  Future<void> _start() async {
    final file = _file;
    final terminal = _terminal;
    if (file == null || terminal == null || _running) return;
    setState(() {
      _running = true;
      _error = null;
      _step = null;
      _warnings = const [];
    });
    final warnings = <String>[];
    final provisioner = widget.provisioner ?? Provisioner();
    String? error;
    try {
      error = await provisioner.run(
        file,
        terminal,
        warnings: warnings,
        onStep: (step) {
          if (mounted) setState(() => _step = step);
        },
      );
    } catch (e) {
      error = e.toString();
    }
    if (!mounted) return;
    if (error != null) {
      setState(() {
        _running = false;
        _error = error;
        _warnings = warnings;
      });
      return;
    }
    await ProvisionSource.consumed(widget.found);
    // 以前の端末での担当者の認証は使えない
    OperatorApprovals.clear();
    if (!mounted) return;
    showMessage(context, '端末を登録しました', MessageType.success);
    await Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => const ProvisioningPage()),
    );
  }

  void _manualSetup() => Navigator.of(context).pushReplacement(
    MaterialPageRoute(builder: (_) => const SetupPage(title: '初期設定')),
  );

  @override
  Widget build(BuildContext context) {
    final file = _file;
    return PopScope(
      canPop: false,
      child: Scaffold(
        appBar: AppHeader(
          'ゼロタッチ設定',
          subtitle: file == null
              ? '設定ファイルを読めませんでした'
              : '${file.storeName.isEmpty ? file.storeId : file.storeName} の端末として自動で設定します',
          showBack: false,
          actions: [
            TextButton.icon(
              onPressed: _running
                  ? null
                  : () => Navigator.of(context).push(
                      MaterialPageRoute(builder: (_) => const NetworkView()),
                    ),
              icon: const Icon(Icons.wifi),
              label: const Text('ネットワークの設定'),
            ),
          ],
        ),
        body: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: file == null
                  ? _unreadable()
                  : _terminal == null
                  ? ProvisionTerminalPrompt(
                      file: file,
                      onSelected: (t) {
                        setState(() => _terminal = t);
                        _start();
                      },
                    )
                  : _progress(file, _terminal!),
            ),
          ),
        ),
      ),
    );
  }

  Widget _unreadable() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      EmptyState(
        icon: Icons.error_outline,
        title: 'ゼロタッチ設定ファイルを使えません',
        message:
            '${widget.found.error ?? ''}\n管理画面で設定ファイルを作り直すか、手動で初期設定してください。',
      ),
      _wideButton('手動で初期設定する', _manualSetup, icon: Icons.edit),
    ],
  );

  Widget _progress(ProvisionFile file, ProvisionTerminal terminal) {
    final failed = _error != null;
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
                  if (file.network.wifiSsid != null)
                    'Wi-Fi: ${file.network.wifiSsid}',
                  if (file.network.ipv4.manual) 'IP: ${terminal.address}',
                  '接続先: ${file.server}',
                ].join('　'),
                style: const TextStyle(color: AppColors.secondary),
              ),
              const SizedBox(height: 16),
              for (final (step, label) in const [
                (ProvisionStep.network, 'ネットワークを設定する'),
                (ProvisionStep.server, 'サーバーにつなぐ'),
                (ProvisionStep.enroll, '端末を登録する'),
              ])
                _stepRow(step, label),
            ],
          ),
        ),
        if (failed) ...[
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: AppColors.dangerSoft,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              [
                _error!,
                ..._warnings.where((w) => !_error!.contains(w)),
              ].join('\n'),
              style: const TextStyle(color: AppColors.danger, height: 1.5),
            ),
          ),
          const SizedBox(height: 16),
          _wideButton('もう一度試す', _start, icon: Icons.refresh),
          const SizedBox(height: 12),
          Row(
            children: [
              if (file.needsTerminalId) ...[
                Expanded(
                  child: _outlined(
                    '端末IDを入れ直す',
                    () => setState(() {
                      _terminal = null;
                      _error = null;
                      _step = null;
                    }),
                  ),
                ),
                const SizedBox(width: 12),
              ],
              Expanded(child: _outlined('手動で初期設定する', _manualSetup)),
            ],
          ),
        ],
      ],
    );
  }

  Widget _stepRow(ProvisionStep step, String label) {
    final current = _step;
    final index = ProvisionStep.values.indexOf(step);
    final currentIndex = current == null
        ? -1
        : ProvisionStep.values.indexOf(current);
    final Widget icon;
    if (_error != null && step == current) {
      icon = const Icon(Icons.error, color: AppColors.danger);
    } else if (index < currentIndex) {
      icon = const Icon(Icons.check_circle, color: AppColors.success);
    } else if (step == current && _running) {
      icon = const SizedBox(
        width: 22,
        height: 22,
        child: CircularProgressIndicator(strokeWidth: 3),
      );
    } else {
      icon = const Icon(Icons.radio_button_unchecked, color: AppColors.muted);
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        children: [
          SizedBox(width: 28, child: Center(child: icon)),
          const SizedBox(width: 12),
          Expanded(child: Text(label, style: const TextStyle(fontSize: 18))),
        ],
      ),
    );
  }

  Widget _wideButton(String label, VoidCallback? onPressed, {IconData? icon}) =>
      SizedBox(
        height: 64,
        child: ElevatedButton.icon(
          onPressed: onPressed,
          icon: Icon(icon ?? Icons.arrow_forward),
          label: Text(label, style: const TextStyle(fontSize: 20)),
        ),
      );

  Widget _outlined(String label, VoidCallback onPressed) => SizedBox(
    height: 56,
    child: OutlinedButton(onPressed: onPressed, child: Text(label)),
  );
}

/// 複数台の設定ファイルで、どの端末として設定するかを端末IDで選ぶ
class ProvisionTerminalPrompt extends StatefulWidget {
  const ProvisionTerminalPrompt({
    super.key,
    required this.file,
    required this.onSelected,
  });

  final ProvisionFile file;
  final ValueChanged<ProvisionTerminal> onSelected;

  @override
  State<ProvisionTerminalPrompt> createState() =>
      _ProvisionTerminalPromptState();
}

class _ProvisionTerminalPromptState extends State<ProvisionTerminalPrompt> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final id = _controller.text.trim();
    if (id.isEmpty) {
      showMessage(context, '端末IDを入力してください', MessageType.error);
      return;
    }
    final terminal = widget.file.terminal(id);
    if (terminal == null) {
      showMessage(context, 'この設定ファイルに端末ID「$id」はありません', MessageType.error);
      return;
    }
    widget.onSelected(terminal);
  }

  @override
  Widget build(BuildContext context) {
    final file = widget.file;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text(
          '端末IDを入力してください',
          style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 8),
        Text(
          'この設定ファイルには ${file.storeName.isEmpty ? '' : '${file.storeName} の'}'
          '端末が ${file.terminals.length} 台入っています。'
          'この PC を設定する端末の端末ID（管理画面の「POS端末」に表示）を入力してください。',
          style: const TextStyle(fontSize: 16, height: 1.6),
        ),
        const SizedBox(height: 20),
        TextEntry(
          controller: _controller,
          allowKana: false,
          keyboardLayout: ScreenKeyboardLayout.alphabet,
          textInputAction: TextInputAction.done,
          onSubmitted: (_) => _submit(),
          decoration: const InputDecoration(
            labelText: '端末ID',
            prefixIcon: Icon(Icons.tablet_android),
          ),
        ),
        const SizedBox(height: 20),
        SizedBox(
          height: 64,
          child: ElevatedButton.icon(
            onPressed: _submit,
            icon: const Icon(Icons.arrow_forward),
            label: const Text('この端末として設定する', style: TextStyle(fontSize: 20)),
          ),
        ),
      ],
    );
  }
}
