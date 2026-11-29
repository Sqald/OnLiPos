/// レシートを、印字されるとおりに画面に表示する。
library;

import 'package:barcode/barcode.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onlipos/receipt/receipt_layout.dart';

class ReceiptPreview extends StatelessWidget {
  const ReceiptPreview({super.key, required this.lines});

  final List<ReceiptLine> lines;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 400,
      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 24),
      decoration: BoxDecoration(
        color: Colors.white,
        border: Border.all(color: const Color(0xFFDDE3EC)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final line in lines)
            line.qr != null ? _qr(line.qr!) : _text(line),
        ],
      ),
    );
  }

  Widget _text(ReceiptLine line) {
    // 罫線は、文字数ではなく幅いっぱいに引く
    if (identical(line, ReceiptLine.rule)) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: 8),
        child: Divider(height: 1, color: Colors.black54),
      );
    }
    return Text(
      line.text.isEmpty ? ' ' : line.text,
      textAlign: switch (line.align) {
        1 => TextAlign.center,
        2 => TextAlign.right,
        _ => TextAlign.left,
      },
      style: TextStyle(
        color: Colors.black,
        height: 1.35,
        fontSize: switch (line.size) {
          3 => 24,
          1 || 2 => 19,
          _ => 15,
        },
        fontWeight: line.bold ? FontWeight.bold : FontWeight.normal,
        fontFeatures: const [FontFeature.tabularFigures()],
      ),
    );
  }

  Widget _qr(String data) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Center(
      child: CustomPaint(size: const Size.square(120), painter: _Qr(data)),
    ),
  );
}

class _Qr extends CustomPainter {
  const _Qr(this.data);
  final String data;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = Colors.black;
    for (final element in Barcode.qrCode().make(
      data,
      width: size.width,
      height: size.height,
    )) {
      if (element is BarcodeBar && element.black) {
        canvas.drawRect(
          Rect.fromLTWH(
            element.left,
            element.top,
            element.width,
            element.height,
          ),
          paint,
        );
      }
    }
  }

  @override
  bool shouldRepaint(_Qr old) => old.data != data;
}
