// テスト用: QR が写ったカメラの1コマ（RGBA）を作る
import 'dart:typed_data';

import 'package:zxing2/qrcode.dart';

/// 640×480 の灰色の画像の中に、QR を少し傾けずに置いた RGBA を作る（カメラで写したのに近い形）
Uint8List frameWithQr(
  String text, {
  int width = 640,
  int height = 480,
  int module = 5,
  bool inverted = false,
  int left = 200,
  int top = 120,
}) {
  final matrix = Encoder.encode(text, ErrorCorrectionLevel.l).matrix!;
  final rgba = Uint8List(width * height * 4);
  final light = inverted ? 30 : 230, dark = inverted ? 230 : 30;
  for (var i = 0; i < width * height; i++) {
    rgba[i * 4] = 200;
    rgba[i * 4 + 1] = 200;
    rgba[i * 4 + 2] = 200;
    rgba[i * 4 + 3] = 255;
  }
  // 周りの余白（4マス）も含めて描く
  final quiet = 4;
  final size = matrix.width + quiet * 2;
  for (var my = 0; my < size; my++) {
    for (var mx = 0; mx < size; mx++) {
      final qx = mx - quiet, qy = my - quiet;
      final on =
          qx >= 0 &&
          qy >= 0 &&
          qx < matrix.width &&
          qy < matrix.height &&
          matrix.get(qx, qy) == 1;
      final v = on ? dark : light;
      for (var dy = 0; dy < module; dy++) {
        for (var dx = 0; dx < module; dx++) {
          final x = left + mx * module + dx, y = top + my * module + dy;
          if (x >= width || y >= height) continue;
          final p = (y * width + x) * 4;
          rgba[p] = v;
          rgba[p + 1] = v;
          rgba[p + 2] = v;
        }
      }
    }
  }
  return rgba;
}
