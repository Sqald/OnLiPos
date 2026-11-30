// カメラの1コマ（RGBA）から QR を読む
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:onlipos/scan/qr_decoder.dart';

import 'support/qr_frame.dart';

void main() {
  const receipt = 'sqald-shibuya-1-00001234';

  test('カメラの1コマの中のレシートの QR を読める', () {
    expect(decodeQrFromRgba(frameWithQr(receipt), 640, 480), receipt);
  });

  test('小さく写っていても読める', () {
    expect(
      decodeQrFromRgba(frameWithQr(receipt, module: 3), 640, 480),
      receipt,
    );
  });

  test('白黒が逆の QR も読める', () {
    expect(
      decodeQrFromRgba(frameWithQr(receipt, inverted: true), 640, 480),
      receipt,
    );
  });

  test('QR が写っていなければ null', () {
    final blank = Uint8List(640 * 480 * 4)..fillRange(0, 640 * 480 * 4, 128);
    expect(decodeQrFromRgba(blank, 640, 480), isNull);
  });

  test('別のスレッドでも読める', () async {
    expect(await decodeQrInBackground(frameWithQr(receipt), 640, 480), receipt);
  });
}
