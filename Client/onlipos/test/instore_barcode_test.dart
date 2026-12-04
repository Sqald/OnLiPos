// 量り売りの値付けラベル（価格を埋め込んだインストアコード）の読み方。
// サーバーの test/models/instore_barcode_test.rb と同じ例で確かめる
import 'package:flutter_test/flutter_test.dart';
import 'package:onlipos/product/product.dart';
import 'package:onlipos/sale/cart_pricing.dart';
import 'package:onlipos/sale/instore_barcode.dart';
import 'package:onlipos/sale/sale_item.dart';

void main() {
  const reader = InstoreBarcode(
    enabled: true,
    prefixes: ['20', '21', '02'],
    itemDigits: 5,
  );

  test('先頭の番号・品番・価格に分け、チェックデジットを確かめる', () {
    final label = reader.parse('2001234003988')!;
    expect([label.prefix, label.itemCode, label.price], ['20', '01234', 398]);
    expect(reader.parse('2001234003989'), isNull, reason: 'チェックデジット違い');
    expect(reader.parse('4901234003985'), isNull, reason: 'お店の番号ではない');
    expect(reader.parse('200123400398'), isNull);
    expect(const InstoreBarcode().parse('2001234003988'), isNull);
    expect(reader.candidateCodes(label), ['01234', '1234', '2001234']);
  });

  test('同期の設定から読み方を作る（長い番号を先に見る）', () {
    final r = InstoreBarcode.fromSettings({
      'instore_barcode': {
        'enabled': true,
        'prefixes': ['21', '290'],
        'item_digits': 5,
        'price_tax_included': false,
      },
    });
    final label = r.parse('2901234005008')!;
    expect([label.prefix, label.itemCode, label.price], ['290', '12340', 500]);
    expect(r.priceTaxIncluded, isFalse);
  });

  test('商品の税区分に合わせて単価にする', () {
    final label = reader.parse('2001234003988')!;
    final meat = Product(
      id: 1,
      code: '01234',
      name: '豚こま',
      price: 0,
      taxRate: 8,
    );
    expect(reader.unitPrice(label, meat, 8, 'round_down'), 398);
    final exclusive = Product(
      id: 1,
      code: '01234',
      name: '豚こま',
      price: 0,
      taxRate: 8,
      taxType: TaxType.exclusive,
    );
    expect(reader.unitPrice(label, exclusive, 8, 'round_down'), 368);
    const excludedLabels = InstoreBarcode(
      enabled: true,
      prefixes: ['20'],
      priceTaxIncluded: false,
    );
    expect(excludedLabels.unitPrice(label, meat, 8, 'round_down'), 429);
    expect(excludedLabels.unitPrice(label, meat, 8, 'round_half_up'), 430);
    expect(excludedLabels.unitPrice(label, meat, 8, 'round_up'), 430);
  });

  test('ラベルの明細は1点ずつ別の行で、ラベルの価格とコードを送る', () {
    final meat = Product(
      id: 1,
      code: '01234',
      name: '豚こま',
      price: 198,
      taxRate: 8,
      soldByWeight: true,
    );
    final item = ScannedItem(
      product: meat,
      labelBarcode: '2001234003988',
      labelPrice: 398,
    );
    expect(item.canMerge(meat), isFalse);
    expect(item.subtotal, 398);
    final copy = ScannedItem.fromJson(item.toJson());
    expect([copy.labelBarcode, copy.labelPrice], ['2001234003988', 398]);

    final quote = const CartPricing().quote([item]);
    expect(quote.total, 398);
    expect(quote.details.single['label_barcode'], '2001234003988');
    expect(quote.details.single['unit_price'], 398);
    expect(quote.details.single.containsKey('weight_grams'), isFalse);
  });
}
