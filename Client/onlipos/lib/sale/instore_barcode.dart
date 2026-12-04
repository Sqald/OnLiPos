/// 価格を埋め込んだインストアコード（量り売りの値付けラベル）を読む。
/// 「先頭の番号 + 品番 + 価格 + チェックデジット」の JAN 13桁。読み方は契約の設定
/// （同期の settings.instore_barcode）に従う。サーバーの InstoreBarcode と同じ結果にすること。
library;

import 'package:onlipos/product/catalog_service.dart';
import 'package:onlipos/product/product.dart';
import 'package:onlipos/product/product_repository.dart';
import 'package:onlipos/sale/sale_item.dart';
import 'package:onlipos/storage/secure_store.dart';

class InstoreLabel {
  const InstoreLabel({
    required this.barcode,
    required this.prefix,
    required this.itemCode,
    required this.price,
  });

  final String barcode;
  final String prefix;
  final String itemCode;
  final int price;
}

class InstoreBarcode {
  const InstoreBarcode({
    this.enabled = false,
    this.prefixes = const [],
    this.itemDigits = 5,
    this.priceTaxIncluded = true,
  });

  factory InstoreBarcode.fromSettings(Map<String, dynamic> settings) {
    final s = settings['instore_barcode'];
    if (s is! Map) return const InstoreBarcode();
    final prefixes = [
      for (final p in (s['prefixes'] as List<dynamic>? ?? const [])) '$p',
    ]..sort((a, b) => b.length.compareTo(a.length));
    return InstoreBarcode(
      enabled: s['enabled'] == true,
      prefixes: prefixes,
      itemDigits: (s['item_digits'] as num?)?.toInt() ?? 5,
      priceTaxIncluded: s['price_tax_included'] != false,
    );
  }

  final bool enabled;
  final List<String> prefixes;
  final int itemDigits;
  final bool priceTaxIncluded;

  /// 読めたらラベルの内容、インストアコードでなければ null
  InstoreLabel? parse(String code) {
    if (!enabled || !RegExp(r'^\d{13}$').hasMatch(code)) return null;
    if (!checkDigitValid(code)) return null;
    final prefix = prefixes.where(code.startsWith).firstOrNull;
    if (prefix == null) return null;
    final priceDigits = 12 - prefix.length - itemDigits;
    if (priceDigits < 3) return null;
    final start = prefix.length;
    return InstoreLabel(
      barcode: code,
      prefix: prefix,
      itemCode: code.substring(start, start + itemDigits),
      price: int.parse(
        code.substring(start + itemDigits, start + itemDigits + priceDigits),
      ),
    );
  }

  /// 品番に当たる商品コードの候補（品番そのまま・先頭の0を除いたもの・先頭の番号＋品番）
  List<String> candidateCodes(InstoreLabel label) {
    final stripped = label.itemCode.replaceFirst(RegExp(r'^0+(?=\d)'), '');
    return {label.itemCode, stripped, label.prefix + label.itemCode}.toList();
  }

  /// ラベルの価格を、商品の税区分（税込 / 税抜）の単価にする
  int unitPrice(
    InstoreLabel label,
    Product product,
    int taxRate,
    String rounding,
  ) {
    if (product.taxType == TaxType.taxFree) return label.price;
    final inclusive = product.taxType == TaxType.inclusive;
    if (priceTaxIncluded == inclusive) return label.price;
    return priceTaxIncluded
        ? divide(label.price * 100, 100 + taxRate, rounding)
        : divide(label.price * (100 + taxRate), 100, rounding);
  }

  /// 正の数の割り算を、消費税の1円未満の設定で丸める
  static int divide(int a, int b, String rounding) => switch (rounding) {
    'round_up' => (a + b - 1) ~/ b,
    'round_half_up' => (2 * a + b) ~/ (2 * b),
    _ => a ~/ b,
  };

  static bool checkDigitValid(String code) {
    var sum = 0;
    for (var i = 0; i < 12; i++) {
      final d = code.codeUnitAt(i) - 48;
      sum += i.isOdd ? d * 3 : d;
    }
    return (10 - sum % 10) % 10 == code.codeUnitAt(12) - 48;
  }

  /// 読み取ったコードが値付けラベルなら、ラベルの価格で1点の明細を作る（違えば null）
  static Future<ScannedItem?> lookup(
    String code,
    ProductRepository repository, {
    bool eatIn = false,
  }) async {
    final reader = InstoreBarcode.fromSettings(
      await CatalogService.instance.settings(),
    );
    final label = reader.parse(code);
    if (label == null) return null;
    for (final candidate in reader.candidateCodes(label)) {
      final product = await repository.findProductByCode(candidate);
      if (product == null) continue;
      final rounding =
          await const SecureStore().read(key: 'TaxRoundingMethod') ??
          'round_down';
      return ScannedItem(
        product: product,
        eatIn: eatIn,
        labelBarcode: code,
        labelPrice: reader.unitPrice(
          label,
          product,
          product.taxRateFor(eatIn),
          rounding,
        ),
      );
    }
    return null;
  }
}
