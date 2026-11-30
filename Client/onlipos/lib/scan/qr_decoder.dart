/// カメラの1コマ（RGBA）から QR コードを読む（OnLiPosOS のカメラ読み取りで使う）。
///
/// Dart だけで読む（zxing2）。画面の動きを止めないよう、[decodeQrInBackground] で別の
/// スレッド（Isolate）で動かす。
library;

import 'dart:isolate';
import 'dart:typed_data';

import 'package:zxing2/qrcode.dart';

/// RGBA の画素から QR コードを読む。見つからなければ null
String? decodeQrFromRgba(Uint8List rgba, int width, int height) {
  final size = width * height;
  if (rgba.length < size * 4) return null;
  // 明るさ（Y）だけにする
  final luminance = Int8List(size);
  for (var i = 0, p = 0; i < size; i++, p += 4) {
    final y = (rgba[p] * 77 + rgba[p + 1] * 150 + rgba[p + 2] * 29) >> 8;
    luminance[i] = y;
  }
  final source = _GrayLuminanceSource(luminance, width, height);
  final hints = DecodeHints()..put(DecodeHintType.tryHarder);
  for (final bitmap in [
    BinaryBitmap(HybridBinarizer(source)),
    // 白黒が逆（黒地に白）の QR も読む
    BinaryBitmap(HybridBinarizer(InvertedLuminanceSource(source))),
  ]) {
    try {
      final text = QRCodeReader().decode(bitmap, hints: hints).text.trim();
      if (text.isNotEmpty) return text;
    } on ReaderException {
      // 見つからない・読めない
    }
  }
  return null;
}

/// 別のスレッドで [decodeQrFromRgba] を動かす
Future<String?> decodeQrInBackground(Uint8List rgba, int width, int height) =>
    Isolate.run(() => decodeQrFromRgba(rgba, width, height));

/// 明るさだけの画素（1画素1バイト）
class _GrayLuminanceSource extends LuminanceSource {
  _GrayLuminanceSource(this._pixels, int width, int height)
    : super(width, height);

  final Int8List _pixels;

  @override
  Int8List getRow(int y, Int8List? row) {
    final out = (row != null && row.length >= width) ? row : Int8List(width);
    out.setRange(0, width, _pixels, y * width);
    return out;
  }

  @override
  Int8List getMatrix() => _pixels;
}
