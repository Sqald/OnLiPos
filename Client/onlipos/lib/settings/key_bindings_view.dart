/// 設定 → キーの割り当て。会計の画面で使うキー（特殊キーボードのキーを含む）に操作を割り当てる。
library;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onlipos/ui/app_header.dart';
import 'package:onlipos/ui/app_theme.dart';
import 'package:onlipos/ui/common.dart';
import 'package:onlipos/ui/key_bindings.dart';
import 'package:onlipos/ui/key_field.dart';

class KeyBindingsView extends StatefulWidget {
  const KeyBindingsView({super.key});

  @override
  State<KeyBindingsView> createState() => _KeyBindingsViewState();
}

class _KeyBindingsViewState extends State<KeyBindingsView> {
  final _bindings = KeyBindings.instance;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _bindings.load().then((_) {
      if (mounted) setState(() => _loading = false);
    });
  }

  Future<void> _add() async {
    final action = await showDialog<String>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: const Text('どの操作を割り当てますか？'),
        children: [
          for (final entry in KeyAction.labels.entries)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, entry.key),
              child: Text(entry.value, style: const TextStyle(fontSize: 17)),
            ),
          SimpleDialogOption(
            onPressed: () => Navigator.pop(ctx, KeyAction.productPrefix),
            child: const Text(
              '商品を1つ足す（商品コードを決める）',
              style: TextStyle(fontSize: 17),
            ),
          ),
        ],
      ),
    );
    if (action == null || !mounted) return;
    var chosen = action;
    if (action == KeyAction.productPrefix) {
      final code = await _askProductCode();
      if (code == null || code.isEmpty || !mounted) return;
      chosen = '${KeyAction.productPrefix}$code';
    }
    final binding = await showDialog<KeyBinding>(
      context: context,
      builder: (_) => _CaptureKeyDialog(action: chosen),
    );
    if (binding == null || !mounted) return;
    final replaced = _bindings.bindings.where(binding.sameKey).firstOrNull;
    if (replaced != null) {
      final ok = await confirm(
        context,
        title: '割り当てを置き換えますか？',
        message:
            '${binding.keyName} には「${KeyAction.label(replaced.action)}」が割り当てられています。',
        okLabel: '置き換える',
      );
      if (!ok) return;
    }
    await _bindings.put(binding);
    if (mounted) setState(() {});
  }

  Future<String?> _askProductCode() {
    final controller = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('足す商品の商品コード'),
        content: SizedBox(
          width: 360,
          child: KeyField(
            controller: controller,
            autofocus: true,
            digitsOnly: false,
            allowKeyboard: true,
            decoration: const InputDecoration(labelText: '商品コード（バーコード）'),
            onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
          ),
        ),
        actions: [
          OutlinedButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('やめる'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, controller.text.trim()),
            child: const Text('次へ'),
          ),
        ],
      ),
    );
  }

  Future<void> _remove(KeyBinding binding) async {
    await _bindings.remove(binding);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final list = _bindings.bindings;
    return Scaffold(
      appBar: const AppHeader('キーの割り当て'),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(20),
              children: [
                SectionCard(
                  title: '会計の画面で使うキー',
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'POS 用キーボードの特殊キー（F13〜F24 など）や F1〜F12 に、よく使う操作や商品を割り当てられます。'
                        '英数字のキーは、バーコードの読み取りと区別できないため Ctrl か Alt と一緒に押すときだけ割り当てられます。'
                        '割り当てはこの端末だけに保存されます。',
                      ),
                      const SizedBox(height: 12),
                      if (list.isEmpty)
                        const EmptyState(
                          icon: Icons.keyboard_outlined,
                          title: 'まだ割り当てていません',
                          message: '「割り当てを追加」を押してください',
                        )
                      else
                        for (final b in list)
                          ListTile(
                            contentPadding: EdgeInsets.zero,
                            leading: const Icon(Icons.keyboard),
                            title: Text(b.keyName),
                            subtitle: Text(KeyAction.label(b.action)),
                            trailing: IconButton(
                              tooltip: '割り当てを消す',
                              icon: const Icon(Icons.delete_outline),
                              onPressed: () => _remove(b),
                            ),
                          ),
                      const SizedBox(height: 12),
                      ElevatedButton.icon(
                        onPressed: _add,
                        icon: const Icon(Icons.add),
                        label: const Text('割り当てを追加'),
                      ),
                    ],
                  ),
                ),
              ],
            ),
    );
  }
}

// 次に押されたキーを読み取る
class _CaptureKeyDialog extends StatefulWidget {
  const _CaptureKeyDialog({required this.action});

  final String action;

  @override
  State<_CaptureKeyDialog> createState() => _CaptureKeyDialogState();
}

class _CaptureKeyDialogState extends State<_CaptureKeyDialog> {
  String? _error;

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.handled;
    final binding = KeyBindings.capture(event, action: widget.action);
    if (binding != null) {
      Navigator.pop(context, binding);
    } else if (!HardwareKeyboard.instance.logicalKeysPressed.every(
      _isModifier,
    )) {
      setState(() => _error = 'このキーは割り当てられません。ほかのキーか、Ctrl / Alt と一緒に押してください');
    }
    return KeyEventResult.handled;
  }

  static bool _isModifier(LogicalKeyboardKey key) => {
    LogicalKeyboardKey.controlLeft,
    LogicalKeyboardKey.controlRight,
    LogicalKeyboardKey.altLeft,
    LogicalKeyboardKey.altRight,
    LogicalKeyboardKey.shiftLeft,
    LogicalKeyboardKey.shiftRight,
  }.contains(key);

  @override
  Widget build(BuildContext context) {
    return Focus(
      autofocus: true,
      onKeyEvent: _onKey,
      child: AlertDialog(
        title: const Text('割り当てるキーを押してください'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('操作: ${KeyAction.label(widget.action)}'),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: const TextStyle(color: AppColors.danger)),
            ],
          ],
        ),
        actions: [
          OutlinedButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('やめる'),
          ),
        ],
      ),
    );
  }
}
