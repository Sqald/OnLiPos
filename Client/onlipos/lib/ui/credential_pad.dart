/// 従業員番号とPINの入力（テンキー付き）。ログイン・担当者認証・勤怠で共通に使う。
library;

import 'package:material_ui/material_ui.dart';
import 'package:onlipos/ui/app_theme.dart';
import 'package:onlipos/ui/key_field.dart';
import 'package:onlipos/ui/num_pad.dart';

class CredentialPad extends StatefulWidget {
  const CredentialPad({
    super.key,
    required this.codeController,
    this.pinController,
    required this.onSubmit,
    this.submitLabel = '確認',
    this.loading = false,
    this.error,
    this.codeLabel = '従業員番号',
    this.leading,
    this.actions,
    this.keyHeight = 58,
  });

  final TextEditingController codeController;

  /// null なら番号だけを入力する
  final TextEditingController? pinController;
  final VoidCallback onSubmit;
  final String submitLabel;
  final bool loading;
  final String? error;
  final String codeLabel;

  /// 入力欄の上に置くもの（営業日など）
  final Widget? leading;

  /// 決定ボタンの代わりに置くもの（出勤・退勤など、複数のボタン）
  final Widget? actions;
  final double keyHeight;

  @override
  State<CredentialPad> createState() => _CredentialPadState();
}

class _CredentialPadState extends State<CredentialPad> {
  final _codeFocus = FocusNode();
  final _pinFocus = FocusNode();

  // テンキーの入力先。ボタンを押して選択が外れても、最後に選んだ欄のままにする
  bool _pinActive = false;

  @override
  void initState() {
    super.initState();
    _codeFocus.addListener(_onFocus);
    _pinFocus.addListener(_onFocus);
    widget.codeController.addListener(_onCleared);
    widget.pinController?.addListener(_onCleared);
  }

  @override
  void dispose() {
    widget.codeController.removeListener(_onCleared);
    widget.pinController?.removeListener(_onCleared);
    _codeFocus.dispose();
    _pinFocus.dispose();
    super.dispose();
  }

  void _onFocus() {
    if (!mounted) return;
    setState(() {
      if (_codeFocus.hasFocus) _pinActive = false;
      if (_pinFocus.hasFocus) _pinActive = widget.pinController != null;
    });
  }

  // 両方が空になったら（次の人の入力）、番号から入力する
  void _onCleared() {
    if (!mounted ||
        !_pinActive ||
        widget.codeController.text.isNotEmpty ||
        (widget.pinController?.text.isNotEmpty ?? false)) {
      return;
    }
    _codeFocus.requestFocus();
  }

  // 番号の次はPINへ進み、どちらも入っていれば決定する
  void _next() {
    final pin = widget.pinController;
    if (pin != null &&
        pin.text.isEmpty &&
        widget.codeController.text.trim().isNotEmpty) {
      _pinFocus.requestFocus();
    } else if (!widget.loading && widget.actions == null) {
      widget.onSubmit();
    }
  }

  @override
  Widget build(BuildContext context) {
    final fields = Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.leading != null) ...[
          widget.leading!,
          const SizedBox(height: 16),
        ],
        KeyField(
          controller: widget.codeController,
          focusNode: _codeFocus,
          autofocus: true,
          digitsOnly: false,
          allowKeyboard: true,
          maxLength: 12,
          style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
          decoration: InputDecoration(
            labelText: widget.codeLabel,
            prefixIcon: const Icon(Icons.person),
          ),
          onSubmitted: (_) => _next(),
        ),
        if (widget.pinController != null) ...[
          const SizedBox(height: 14),
          KeyField(
            controller: widget.pinController!,
            focusNode: _pinFocus,
            obscureText: true,
            maxLength: 6,
            style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
            decoration: const InputDecoration(
              labelText: 'PIN（暗証番号）',
              prefixIcon: Icon(Icons.lock),
            ),
            onSubmitted: (_) => _next(),
          ),
        ],
        if (widget.error != null && widget.error!.isNotEmpty) ...[
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.dangerSoft,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Row(
              children: [
                const Icon(Icons.error_outline, color: AppColors.danger),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    widget.error!,
                    style: const TextStyle(color: AppColors.danger),
                  ),
                ),
              ],
            ),
          ),
        ],
        const SizedBox(height: 16),
        widget.actions ??
            SizedBox(
              height: 58,
              child: ElevatedButton(
                onPressed: widget.loading ? null : _next,
                child: widget.loading
                    ? const SizedBox(
                        width: 24,
                        height: 24,
                        child: CircularProgressIndicator(strokeWidth: 3),
                      )
                    : Text(
                        widget.submitLabel,
                        style: const TextStyle(fontSize: 20),
                      ),
              ),
            ),
      ],
    );
    final pad = NumPad(
      controller: _pinActive ? widget.pinController! : widget.codeController,
      maxLength: _pinActive ? 6 : 12,
      keyHeight: widget.keyHeight,
    );

    return LayoutBuilder(
      builder: (context, box) {
        if (box.maxWidth < 520) {
          return Column(
            mainAxisSize: MainAxisSize.min,
            children: [fields, const SizedBox(height: 16), pad],
          );
        }
        return Row(
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Expanded(child: fields),
            const SizedBox(width: 24),
            SizedBox(width: 264, child: pad),
          ],
        );
      },
    );
  }
}
