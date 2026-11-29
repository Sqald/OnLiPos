/// 客用表示へカートの内容を送る。
/// - 同じ PC の2つ目の画面: LocalCustomerDisplay（設定画面で選ぶ。OnLiPosOS では最初から使う）
/// - ほかの端末のブラウザ: サーバーの客用表示ページ（設定画面で有効にした端末だけ送る）
/// 会計操作を待たせないよう、送信の結果は待たない。
library;

import 'dart:async';

import 'package:onlipos/customer_display/customer_display_screen.dart';
import 'package:onlipos/customer_display/local_customer_display.dart';
import 'package:onlipos/sale/sale_extras_api.dart';
import 'package:onlipos/sale/sale_item.dart';
import 'package:onlipos/storage/secure_store.dart';
import 'package:onlipos/ui/common.dart';

class CustomerDisplay {
  static const storageKey = 'CustomerDisplayEnabled';
  static const _storage = SecureStore();
  static const _thanksDuration = Duration(seconds: 8);
  static Timer? _timer;
  static Timer? _resetTimer;
  static bool? _enabled;
  static DateTime? _thanksUntil;

  /// ブラウザの客用表示へ送るか
  static Future<bool> isEnabled() async =>
      _enabled ??= await _storage.read(key: storageKey) == 'true';

  static Future<void> setEnabled(bool value) async {
    _enabled = value;
    await _storage.write(key: storageKey, value: value.toString());
  }

  /// 連続した変更はまとめて1回だけ送る
  static void update(List<ScannedItem> items, int total) {
    // 会計直後の「ありがとうございました」は、次の商品を読むまで少しの間残す
    if (items.isEmpty &&
        _thanksUntil != null &&
        DateTime.now().isBefore(_thanksUntil!)) {
      return;
    }
    _thanksUntil = null;
    _resetTimer?.cancel();
    final lines = items.reversed
        .map(
          (i) => CustomerDisplayLine(
            i.bundleName ?? i.product.name,
            i.quantity,
            i.subtotal,
          ),
        )
        .toList();
    LocalCustomerDisplay.show(CustomerDisplayState(items: lines, total: total));

    // 無効な端末では何もしない（未確認なら確認してから送る）
    if (_enabled == false) return;
    _timer?.cancel();
    _timer = Timer(const Duration(milliseconds: 500), () async {
      if (!await isEnabled()) return;
      await SaleExtrasApi.updateCustomerDisplay(
        items: lines.map((l) => l.toJson()).toList(),
        total: total,
      );
    });
  }

  /// 会計が終わったとき
  static void thanks({required int total, int? paid, int change = 0}) {
    _thanksUntil = DateTime.now().add(_thanksDuration);
    // 次の商品を読まなければ、少ししてから「いらっしゃいませ」に戻す
    _resetTimer?.cancel();
    _resetTimer = Timer(
      _thanksDuration + const Duration(milliseconds: 200),
      () => update(const [], 0),
    );
    LocalCustomerDisplay.show(
      CustomerDisplayState(total: total, paid: paid, change: change),
    );
    if (_enabled == false) return;
    _timer?.cancel();
    _timer = Timer(Duration.zero, () async {
      if (!await isEnabled()) return;
      await SaleExtrasApi.updateCustomerDisplay(
        items: const [],
        total: total,
        message: change > 0 ? 'お釣り ${yen(change)}　ありがとうございました' : 'ありがとうございました',
      );
    });
  }
}
