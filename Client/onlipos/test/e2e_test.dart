// 本物のサーバーにつないだ通し試験。環境変数 E2E_URL / E2E_LOGIN を指定したときだけ動く。
// 端末の登録 → 開設 → いろいろな会計 → 返品・取消 → 点検・入出金 → 精算 までを、
// 端末の実際の処理（同期・金額の計算・送信・印字）で行い、印字とジャーナルが一致することを確認する。
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onlipos/api/pos_api_client.dart';
import 'package:onlipos/cash/cash_log_api.dart';
import 'package:onlipos/inventory/inventory_api.dart';
import 'package:onlipos/inventory/stock_check_api.dart';
import 'package:onlipos/journal/journal_api.dart';
import 'package:onlipos/journal/journal_types.dart';
import 'package:onlipos/login/login_api.dart';
import 'package:onlipos/price/price_api.dart';
import 'package:onlipos/product/catalog_service.dart';
import 'package:onlipos/product/master_sync_api.dart';
import 'package:onlipos/product/product.dart';
import 'package:onlipos/product/product_lookup_api.dart';
import 'package:onlipos/product/product_repository.dart';
import 'package:onlipos/receipt/receipt_document.dart';
import 'package:onlipos/receipt/receipt_layout.dart';
import 'package:onlipos/receipt/receipt_printer.dart';
import 'package:onlipos/refund/refund_api.dart';
import 'package:onlipos/sale/cart_pricing.dart';
import 'package:onlipos/sale/hold_order_api.dart';
import 'package:onlipos/sale/offline_sale_repository.dart';
import 'package:onlipos/sale/sale_extras_api.dart';
import 'package:onlipos/sale/sale_item.dart';
import 'package:onlipos/sale/send_to_api.dart';
import 'package:onlipos/sale/store_sales_api.dart';
import 'package:onlipos/sale/table_order_api.dart';
import 'package:onlipos/sale/transfer_order_api.dart';
import 'package:onlipos/setup/setup_api.dart';
import 'package:onlipos/startup/open_api.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

final url = Platform.environment['E2E_URL'];
final loginName = Platform.environment['E2E_LOGIN'] ?? '';
const storage = FlutterSecureStorage();

typedef Json = Map<String, dynamic>;

// 画面と同じく、すべての金種の枚数を送る
Map<int, int> drawer(Map<int, int> counts) => {
  for (final d in const [10000, 5000, 1000, 500, 100, 50, 10, 5, 1])
    d: counts[d] ?? 0,
};

void main() {
  if (url == null) {
    test('通し試験', () {}, skip: 'E2E_URL が未設定');
    return;
  }
  TestWidgetsFlutterBinding.ensureInitialized();

  final jobs = <String>[];
  late ServerSocket printer;
  late Map<String, Product> products;
  late CartPricing pricing;
  final employees = <String, int>{};
  final today = DateTime.now().toIso8601String().substring(0, 10);

  setUpAll(() async {
    HttpOverrides.global = null;
    FlutterSecureStorage.setMockInitialValues({
      'PrinterIP': '127.0.0.1',
      'StoreName': '通し試験店',
    });
    final dir = Directory.systemTemp.createTempSync('onlipos_e2e');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => dir.path,
        );
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
    ReceiptPrinter.encoderOverride = (t) async => utf8.encode(t);
    printer = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    printer.listen((s) {
      final bytes = <int>[];
      s.listen(
        bytes.addAll,
        onDone: () {
          jobs.add(utf8.decode(bytes, allowMalformed: true));
          s.destroy();
        },
      );
    });
    ReceiptPrinter.portOverride = printer.port;
  });
  tearDownAll(() => printer.close());

  Future<void> authenticate(String code, String permission) async {
    final result = await LoginApi.verifyEmployee(
      code: code,
      pin: '1234',
      permission: permission,
    );
    expect(result['success'], true, reason: '$result');
    employees[code] = result['employee_id'] as int;
  }

  // 印字の内容（制御コードを除く）に、レシートのすべての行が順に入っているか
  void expectPrinted(String job, List<ReceiptLine> lines) {
    var from = 0;
    for (final line in lines) {
      final text = (line.qr ?? line.text).replaceAll('¥', r'\');
      if (text.isEmpty) continue;
      final at = job.indexOf(text, from);
      expect(at, isNot(-1), reason: '「$text」が印字されていない');
      from = at + text.length;
    }
  }

  Future<String> printAndWait(ReceiptDocument d, {bool reprint = false}) async {
    final before = jobs.length;
    final result = await ReceiptPrinter.printReceipt(d, reprint: reprint);
    expect(result, PrintResult.printed);
    while (jobs.length == before) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    return jobs.last;
  }

  Future<Json> journalOf(String receiptNumber, String type) async {
    await authenticate('1001', 'view_journal');
    final list = await JournalApi.fetchList(
      employeeId: employees['1001']!,
      date: today,
      type: type,
    );
    final summary = (list['entries'] as List).cast<Json>().firstWhere(
      (e) => e['receipt_number'] == receiptNumber,
    );
    final detail = await JournalApi.fetchDetail(
      employeeId: employees['1001']!,
      id: summary['id'] as int,
    );
    return detail['entry'] as Json;
  }

  // 会計 → 印字 → ジャーナル → 再印字 がすべて一致することを確かめる
  Future<({Json response, ReceiptDocument local})> sell(
    List<ScannedItem> items, {
    List<({int method, int amount})> Function(int total)? pay,
    int? tendered,
    OrderDiscount? discount,
    String? customer,
    bool age = false,
    String note = '',
    bool sameAsLocal = true,
  }) async {
    final quote = pricing.quote(items, orderDiscount: discount);
    if (quote.needsDiscountApproval) await authenticate('1002', 'discount');
    final payments =
        pay?.call(quote.total) ?? [(method: 0, amount: quote.total)];
    final settings = await CatalogService.instance.settings();
    final invoice = await storage.read(key: 'InvoiceRegistrationNumber') ?? '';
    ReceiptDocument build(String number, DateTime at) =>
        ReceiptDocuments.localSale(
          storeName: '通し試験店',
          receiptNumber: number,
          issuedAt: at,
          invoiceNumber: invoice,
          quote: quote,
          discounts: [
            ...quote.promotions,
            if (quote.orderDiscount > 0)
              (name: discount!.reason, amount: quote.orderDiscount),
          ],
          payments: payments,
          tendered: tendered,
          note: note,
          footer: settings['receipt_footer']?.toString() ?? '',
        );
    final response = await SentToApi().sendSale(
      totalAmount: quote.total,
      subtotalExTax: quote.total - quote.tax,
      taxAmount: quote.tax,
      receiptNumber: '',
      employeeId: employees['1001']!,
      details: quote.details,
      payments: [
        for (final p in payments) {'method': p.method, 'amount': p.amount},
      ],
      customerCode: customer,
      ageVerified: age,
      tenderedAmount: tendered,
      receiptNote: note,
      localReceipt: build,
      saleOptions: {
        if (quote.promotionDiscount > 0)
          'promotion_discount_total': quote.promotionDiscount,
        'coupon_code': ?discount?.couponCode,
        if (discount != null && discount.couponCode == null) ...{
          'order_discount_type': discount.type,
          'order_discount_value': discount.value,
          'order_discount_reason': discount.reason,
        },
      },
    );
    OperatorApprovals.clear('discount');
    expect(response['success'], true);
    final receipt = response['receipt'] as ReceiptDocument;
    final number = response['receipt_number'] as String;

    if (response['offline'] != true) {
      final printed = await printAndWait(receipt);
      expectPrinted(printed, ReceiptLayout.lines(receipt));
      final entry = await journalOf(number, 'sale');
      expect(entry['receipt'], receipt, reason: 'ジャーナルと印字の内容が違う');
      final again = await printAndWait(
        entry['receipt'] as ReceiptDocument,
        reprint: true,
      );
      // 再印字は「再印字」の1行を除いて、はじめの印字と同じ
      expect(
        again.replaceFirst(RegExp(r'\x1Ba\x01\x1B!\x08（再印字）\n\x1B!\x00'), ''),
        printed,
      );
    }
    // 通信できないときに端末だけで作るレシートとも、金額・明細が一致する
    final local = build(number, DateTime.parse(receipt['issued_at'] as String));
    if (sameAsLocal) {
      for (final key in [
        'lines',
        'discounts',
        'tax_breakdown',
        'subtotal_ex_tax',
        'tax_amount',
        'total_amount',
        'tendered',
        'change',
        'footer',
        'note',
        'invoice_number',
        'issued_at',
      ]) {
        expect(receipt[key], local[key], reason: '$key: サーバーと端末の違い');
      }
    }
    return (response: response, local: local);
  }

  ScannedItem item(
    String name, {
    int quantity = 1,
    int? grams,
    bool eatIn = false,
    int? price,
    String? reason,
    List<OptionItem> options = const [],
  }) => ScannedItem(
    product: products[name]!,
    quantity: quantity,
    weightGrams: grams,
    eatIn: eatIn,
    overridePrice: price,
    discountReason: reason,
    options: options,
  );

  test('端末の登録: 誤りは理由を返し、正しければ登録できる', () async {
    final wrong = await SetupApi().posLogin(
      url: url!,
      userLogin: loginName,
      storeName: 'e2estore',
      posName: 'pos1',
      posPassword: '000000',
    );
    expect(wrong, isNotNull);
    final error = await SetupApi().posLogin(
      url: url!,
      userLogin: loginName,
      storeName: 'e2estore',
      posName: 'pos1',
      posPassword: '123456',
    );
    expect(error, isNull);
    final reused = await SetupApi().posLogin(
      url: url!,
      userLogin: loginName,
      storeName: 'e2estore',
      posName: 'pos1',
      posPassword: '123456',
    );
    expect(reused, isNotNull, reason: 'パスワードは1回だけ使える');
  });

  test('商品の同期', () async {
    final creds = await PosApiClient.credentials();
    await ProductSyncService(
      baseUrl: creds.baseUrl,
      authToken: creds.token,
    ).syncProducts();
    final all = await ProductRepository().getAllProducts();
    products = {for (final p in all) p.name: p};
    // 廃盤の1件は会計に出さない
    expect(products.length, 49);
    pricing = await CatalogService.instance.cartPricing();
    final found = await ProductLookupApi.lookupByCode(products['クロワッサン']!.code);
    expect(found?.name, 'クロワッサン');
  });

  test('業務開始 → レジ開設 → 再起動後は開設済みと分かる', () async {
    Future<Json> login(String pin) => LoginApi.userLogin(
      code: '1001',
      pin: pin,
      openDate: today,
      permission: 'open_register',
    );
    expect((await login('9999'))['success'], false);
    final result = await login('1234');
    expect(result['register_session'], isNull);
    employees['1001'] = result['employee_id'] as int;
    final open = await OpenApi().openStore(
      employeeId: employees['1001']!,
      openDate: today,
      cashDrawer: drawer({10000: 2, 1000: 10}),
      totalAmount: 30000,
    );
    expect(open['success'], true, reason: '$open');
    final again = await login('1234');
    expect((again['register_session'] as Map)['business_date'], today);
  });

  group('会計', () {
    test('現金・お釣り', () async {
      final r = await sell(
        [item('クロワッサン', quantity: 2), item('エコバッグ')],
        tendered: 5000,
        note: '卓 3',
      );
      final receipt = r.response['receipt'] as Json;
      expect(receipt['change'], 5000 - 990);
      expect(receipt['receipt_url'], contains('/r/'));
    });

    test('店内飲食は店内の価格・税率になる', () async {
      final r = await sell([
        item('クロワッサン', eatIn: true),
        item('食パン（1斤）'),
      ], tendered: 1000);
      expect((r.response['receipt'] as Json)['total_amount'], 224 + 380);
    });

    test(
      '量り売り',
      () => sell([
        item('牛こま切れ', grams: 350),
        item('ポテトサラダ', grams: 123),
      ], tendered: 2000),
    );

    test(
      '外税・非課税',
      () => sell([
        item('業務用コピー用紙（税抜価格）'),
        item('ギフト券 1,000円'),
        item('レジ袋 M', quantity: 3),
      ], tendered: 3000),
    );

    test('オプション', () async {
      final curry = products['カレーパン']!;
      final options = curry.optionGroups.single.items;
      expect(options.length, 2);
      await sell([
        item('カレーパン', quantity: 2, options: options),
        item('カレーパン'),
      ], tendered: 2000);
    });

    test(
      'サイズ違いの商品',
      () => sell([
        item('ロゴTシャツ S'),
        item('ロゴTシャツ L', quantity: 2),
      ], pay: (t) => [(method: 1, amount: t)]),
    );

    test('タイムセール', () async {
      final r = await sell([item('バゲット', quantity: 2)], tendered: 1000);
      final line = ((r.response['receipt'] as Json)['lines'] as List).single;
      expect((line as Map)['original_unit_price'], 320);
      expect(line['discount_reason'], '夕方セール');
    });

    test('まとめ買い割引', () async {
      final r = await sell([
        item('あんぱん', quantity: 2),
        item('メロンパン', quantity: 2),
        item('緑茶 500ml'),
      ], tendered: 1000);
      expect((r.response['receipt'] as Json)['discounts'], isNotEmpty);
    });

    test(
      '手動の値引きと合計からの割引',
      () => sell(
        [
          item('オリジナルマグカップ', price: 1500, reason: '展示品'),
          item('ノート B5', quantity: 3),
        ],
        discount: const OrderDiscount(
          type: 'percent',
          value: 10,
          reason: '常連割引',
        ),
        tendered: 2000,
      ),
    );

    test('値引きの権限者の確認がなければ受け付けない', () async {
      OperatorApprovals.clear('discount');
      final quote = pricing.quote([item('ノート B5', price: 1)]);
      await expectLater(
        SentToApi().sendSale(
          totalAmount: quote.total,
          receiptNumber: '',
          employeeId: employees['1001']!,
          details: quote.details,
          payments: [
            {'method': 0, 'amount': quote.total},
          ],
        ),
        throwsA(
          isA<SaleRejectedException>().having(
            (e) => e.code,
            'code',
            'discount_approval_required',
          ),
        ),
      );
    });

    test('クーポン', () async {
      final check = await SaleExtrasApi.checkCoupon('SALE100', 1650);
      final coupon = check['coupon'] as Json;
      await sell(
        [item('オリジナルマグカップ')],
        discount: OrderDiscount(
          type: coupon['discount_type'] as String,
          value: coupon['discount_value'] as int,
          reason: coupon['name'] as String,
          couponCode: coupon['code'] as String,
        ),
        tendered: 2000,
      );
    });

    test('会員・ポイントの併用', () async {
      final found = await SaleExtrasApi.findCustomer('C0001');
      final customer = (found['customers'] as List).single as Json;
      final r = await sell(
        [item('オリジナルマグカップ')],
        customer: customer['code'] as String,
        pay: (t) => [(method: 4, amount: 150), (method: 0, amount: t - 150)],
        tendered: 2000,
      );
      final receipt = r.response['receipt'] as Json;
      expect(receipt['points_earned'], 15);
      expect(receipt['points_balance'], 500 - 150 + 15);
      final text = ReceiptLayout.lines(receipt).map((l) => l.text);
      expect(text, contains('今回ポイント 15 / 残高 365'));
    });

    test(
      '支払い方法の組み合わせ（カード・電子マネー・現金）',
      () => sell(
        [item('カツサンド', quantity: 3)],
        pay: (t) => [
          (method: 1, amount: 500),
          (method: 3, amount: 500),
          (method: 0, amount: t - 1000),
        ],
        tendered: 1000,
      ),
    );

    test('年齢確認', () async {
      expect(pricing.quote([item('缶ビール 350ml')]).requiredAge, 20);
      await sell([item('缶ビール 350ml')], age: true, tendered: 500);
    });

    test('セット商品', () async {
      final repository = ProductRepository();
      final bundle = await repository.findBundleByCode('SET1');
      final set = await repository.bundleItem(bundle!, quantity: 2);
      await sell([set!, item('緑茶 500ml')], tendered: 2000);
    });

    test(
      '全額割引（0円）',
      () => sell(
        [item('ボールペン 黒')],
        discount: const OrderDiscount(
          type: 'percent',
          value: 100,
          reason: 'お試し',
        ),
        pay: (t) => [],
      ),
    );

    test('同じ会計を送り直しても1件だけで、同じレシートが返る', () async {
      final quote = pricing.quote([item('ノート B5')]);
      final id = SentToApi.newRequestId();
      Future<Json> send() => SentToApi().sendSale(
        requestId: id,
        totalAmount: quote.total,
        receiptNumber: '',
        employeeId: employees['1001']!,
        details: quote.details,
        payments: [
          {'method': 0, 'amount': quote.total},
        ],
        tenderedAmount: 500,
      );
      final first = await send();
      final second = await send();
      expect(second['receipt_number'], first['receipt_number']);
      expect(second['receipt'], first['receipt']);
    });
  });

  test('オフライン会計: 番号が重ならず、ジャーナルは印字した内容と同じ', () async {
    await storage.write(key: 'AccessUrl', value: 'http://127.0.0.1:9');
    final offline = [
      await sell([item('クロワッサン', quantity: 3)], tendered: 1000, note: '卓 9'),
      await sell([item('牛こま切れ', grams: 200)], tendered: 1000),
    ];
    expect(offline.every((o) => o.response['offline'] == true), isTrue);
    await storage.write(key: 'AccessUrl', value: url!);
    expect(await OfflineSaleRepository().getPendingCount(), 2);

    // 送信の前に、オンラインで別の会計をする（番号を取り合わないこと）
    final online = await sell([item('ノート B5')], tendered: 200);
    for (var i = 0; i < 100; i++) {
      await SentToApi().drainOfflineQueue();
      if (await OfflineSaleRepository().getPendingCount() == 0) break;
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    expect(await OfflineSaleRepository().getPendingCount(), 0);
    expect(await OfflineSaleRepository().getFailedCount(), 0);
    final numbers = [
      for (final s in [...offline, online]) s.response['receipt_number'],
    ];
    expect(numbers.toSet().length, 3);

    for (final sale in offline) {
      final entry = await journalOf(
        sale.response['receipt_number'] as String,
        'sale',
      );
      expect(entry['receipt'], sale.response['receipt']);
    }
  });

  test('返品: 分けて返品でき、印字とジャーナルが同じ', () async {
    final sale = await sell([
      item('クロワッサン', quantity: 3),
      item('エコバッグ'),
    ], tendered: 2000);
    final number = sale.response['receipt_number'] as String;
    var refunded = 0;
    for (final quantity in [1, 2]) {
      final found = await RefundApi.getSaleByReceipt(number);
      final line = (found['details'] as List).cast<Json>().firstWhere(
        (d) => d['product_name'] == 'クロワッサン',
      );
      await authenticate('1001', 'refund');
      await authenticate('1002', 'refund');
      final result = await RefundApi.createRefund(
        receiptNumber: number,
        employeeIds: [employees['1001']!, employees['1002']!],
        details: [
          {'saledetail_id': line['id'], 'quantity': quantity},
        ],
      );
      expect(result['success'], true, reason: '$result');
      OperatorApprovals.clear('refund');
      refunded += result['total_refund_amount'] as int;
      final receipt = result['receipt'] as ReceiptDocument;
      final job = await printAndWait(receipt);
      expectPrinted(job, ReceiptLayout.lines(receipt));
      final entry = await journalOf(
        result['refund_receipt_number'] as String,
        'refund',
      );
      expect(entry['receipt'], receipt);
    }
    expect(refunded, 660);
  });

  test('返品は、同じ人2回では受け付けない', () async {
    final sale = await sell([item('ノート B5')], tendered: 200);
    final number = sale.response['receipt_number'] as String;
    final found = await RefundApi.getSaleByReceipt(number);
    await authenticate('1001', 'refund');
    final result = await RefundApi.createRefund(
      receiptNumber: number,
      employeeIds: [employees['1001']!, employees['1001']!],
      details: [
        {
          'saledetail_id': ((found['details'] as List).first as Json)['id'],
          'quantity': 1,
        },
      ],
    );
    expect(result['success'], false);
    OperatorApprovals.clear('refund');
  });

  test('取消', () async {
    final sale = await sell([item('ノート B5')], tendered: 200);
    await authenticate('1001', 'view_sales');
    final list = await SaleExtrasApi.sales(
      employeeId: employees['1001']!,
      date: today,
    );
    final row = (list['sales'] as List).cast<Json>().firstWhere(
      (s) => s['receipt_number'] == sale.response['receipt_number'],
    );
    await authenticate('1001', 'refund');
    await authenticate('1002', 'refund');
    final result = await SaleExtrasApi.voidSale(
      saleId: row['id'] as int,
      employeeIds: [employees['1001']!, employees['1002']!],
      reason: '打ち間違い',
    );
    expect(result['success'], true, reason: '$result');
    OperatorApprovals.clear('refund');
  });

  test('領収書: 2回目は再発行になる', () async {
    final sale = await sell([
      item('オリジナルマグカップ', quantity: 40),
    ], pay: (t) => [(method: 1, amount: t)]);
    final found = await RefundApi.getSaleByReceipt(
      sale.response['receipt_number'] as String,
    );
    for (final reissue in [false, true]) {
      final result = await SentToApi().issueReceipt(
        saleId: (found['sale'] as Json)['id'] as int,
        employeeId: employees['1001']!,
        addressee: '株式会社見本',
      );
      expect(result['reissue'], reissue);
      final before = jobs.length;
      final printed = await ReceiptPrinter.printFormalReceipt(
        receipt: result['receipt'] as Json,
        reissue: reissue,
      );
      expect(printed.ok, true);
      while (jobs.length == before) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect(jobs.last, contains('株式会社見本  様'));
      expect(jobs.last, contains(r'\66,000-'));
      expect(jobs.last, contains('収入印紙'));
      expect(jobs.last.contains('（再発行）'), reissue);
    }
  });

  test('保留・卓・転送: 店内・量り売り・オプションを保ったまま受け渡せる', () async {
    final items = [
      item('クロワッサン', quantity: 2, eatIn: true),
      item('牛こま切れ', grams: 350),
      item('カレーパン', options: products['カレーパン']!.optionGroups.single.items),
      item('ノート B5', price: 100, reason: '見切り'),
    ];
    final total = pricing.quote(items).total;
    void same(List<ScannedItem> received) {
      final quote = pricing.quote(received);
      expect(quote.total, total);
      expect(quote.receiptDetails, pricing.quote(items).receiptDetails);
    }

    final hold = await HoldOrderApi.createHold(
      operatorName: '担当',
      operatorId: employees['1001']!,
      totalAmount: total,
      items: items,
    );
    expect((await HoldOrderApi.getAllHolds()).map((h) => h.holdNumber), [hold]);
    same((await HoldOrderApi.recallHold(hold))!.items);
    expect(await HoldOrderApi.recallHold(hold), isNull, reason: '1回だけ');

    await TableOrderApi.saveItems('7', items);
    expect(await TableOrderApi.getActiveTables(), contains('7'));
    same(await TableOrderApi.getItems('7'));
    await TableOrderApi.clearTable('7');
    expect(await TableOrderApi.getActiveTables(), isNot(contains('7')));

    final transfer = await TransferOrderApi.createTransfer(
      operatorName: '担当',
      operatorId: employees['1001']!,
      totalAmount: total,
      items: items,
    );
    same((await TransferOrderApi.claimTransfer(transfer)).items);
  });

  test('厨房: 受付 → 調理 → 提供', () async {
    final sent = await SaleExtrasApi.sendKitchen(
      requestId: SentToApi.newRequestId(),
      tableNumber: '3',
      items: [
        {
          'product_id': products['カレーパン']!.id,
          'name': 'カレーパン',
          'quantity': 2,
          'options': ['温め'],
        },
      ],
    );
    expect(sent['success'], true, reason: '$sent');
    for (final status in ['waiting', 'accepted']) {
      final list = await SaleExtrasApi.kitchenOrders();
      final order = (list['kitchen_orders'] as List).single as Json;
      expect(order['status'], status);
      await SaleExtrasApi.updateKitchenOrder(order['id'] as int, 'advance');
    }
    final rest = await SaleExtrasApi.kitchenOrders();
    expect(rest['kitchen_orders'], isEmpty);
  });

  test('在庫: 見る・入出庫', () async {
    int quantityOf(Json result) =>
        (result['stocks'] as List).cast<Json>().firstWhere(
              (s) => s['product_name'] == '単3乾電池（4本）',
            )['quantity']
            as int;
    final before = quantityOf(await StockCheckApi.fetchStocks());
    await authenticate('1001', 'inventory');
    final result = await InventoryApi().moveStocks(
      employeeId: employees['1001']!,
      movements: [
        {
          'jan_code': products['単3乾電池（4本）']!.code,
          'quantity': 12,
          'direction': 'in',
        },
        {
          'jan_code': products['単3乾電池（4本）']!.code,
          'quantity': 2,
          'direction': 'out',
        },
      ],
    );
    expect(result['success'], true, reason: '$result');
    expect(quantityOf(await StockCheckApi.fetchStocks()), before + 10);
  });

  test('棚卸: 足す・置き換える', () async {
    await authenticate('1001', 'inventory');
    final list = await SaleExtrasApi.stocktakes();
    final id = ((list['stocktakes'] as List).single as Json)['id'] as int;
    Future<Json> count(int quantity, bool add) => SaleExtrasApi.countStock(
      stocktakeId: id,
      employeeId: employees['1001']!,
      code: products['ノート B5']!.code,
      quantity: quantity,
      add: add,
    );
    expect((await count(5, true))['counted_quantity'], 5);
    expect((await count(3, true))['counted_quantity'], 8);
    expect((await count(6, false))['counted_quantity'], 6);
  });

  test('店舗の価格: 変える・戻す', () async {
    await authenticate('1001', 'edit_prices');
    final id = products['ボールペン 黒']!.id;
    Future<int?> storePrice() async {
      final list = await PriceApi.fetchStorePrices(
        employeeId: employees['1001']!,
        query: 'ボールペン',
        lastId: 0,
      );
      return ((list['products'] as List).single as Json)['store_price'] as int?;
    }

    await PriceApi.updateStorePrice(
      employeeId: employees['1001']!,
      productId: id,
      mode: 'store',
      amount: 99,
    );
    expect(await storePrice(), 99);
    await PriceApi.updateStorePrice(
      employeeId: employees['1001']!,
      productId: id,
      mode: 'list',
      amount: null,
    );
    expect(await storePrice(), isNull);
  });

  test('勤怠: 出勤 → 休憩 → 退勤', () async {
    for (final punch in ['clock_in', 'break_start', 'break_end', 'clock_out']) {
      final r = await SaleExtrasApi.punch(
        code: '1002',
        pin: '1234',
        punch: punch,
      );
      expect(r['success'], true, reason: '$punch $r');
    }
    final again = await SaleExtrasApi.punch(
      code: '1002',
      pin: '1234',
      punch: 'clock_out',
    );
    expect(again['success'], false);
  });

  test('途中回収・入出金・点検・売上・精算が、現金の動きと合う', () async {
    final api = CashLogApi();
    await authenticate('1001', 'cash_pickup');
    final id = employees['1001']!;
    final before =
        (await api.fetchCashCheckContext())['expected_amount'] as int? ?? 0;
    final pickup = await api.cashPickup(
      employeeId: id,
      amount: 1000,
      reason: '金庫へ',
    );
    expect(pickup['success'], true, reason: '$pickup');
    final movement = await api.cashMovement(
      employeeId: id,
      kind: 'misc_in',
      amount: 300,
      reason: 'テスト',
    );
    expect(movement['success'], true, reason: '$movement');

    await authenticate('1001', 'cash_check');
    final expected =
        (await api.fetchCashCheckContext())['expected_amount'] as int;
    if (before != 0) expect(expected, before - 1000 + 300);
    final counted = drawer({10000: expected ~/ 10000, 1: expected % 10000});
    final check = await api.cashCheck(
      employeeId: id,
      cashDrawer: counted,
      totalAmount: expected,
    );
    expect(check['success'], true, reason: '$check');
    final x = await api.fetchRegisterReport(employeeId: id);
    expect(x['report_type'], 'x', reason: '$x');
    expect((await ReceiptPrinter.printRegisterReport(x)).ok, true);

    await authenticate('1001', 'view_sales');
    final summary = await StoreSalesApi.fetchSummary(
      employeeId: id,
      from: today,
      to: today,
    );
    expect(summary['success'], true);
    final totals = x['totals'] as Json;
    expect(summary['total_amount'], totals['sales_total']);
    expect(summary['sales_count'], totals['sales_count']);

    await authenticate('1001', 'close_register');
    final close = await api.closeRegister(
      employeeId: id,
      cashDrawer: counted,
      totalAmount: expected,
    );
    expect(close['success'], true, reason: '$close');
    final z = await api.fetchRegisterReport(
      employeeId: id,
      zNumber: ((close['register_session'] as Json)['z_number'] as num).toInt(),
    );
    expect(z['report_type'], 'z', reason: '$z');
    expect(z['cash_diff_amount'], 0);
    final before2 = jobs.length;
    expect((await ReceiptPrinter.printRegisterReport(z)).ok, true);
    while (jobs.length == before2) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(jobs.last, contains('精算レポート (Z)'));
    expect(jobs.last, contains(r'過不足  \0'));
    expect(jobs.last, isNot(contains('house_account')));

    final login = await LoginApi.userLogin(
      code: '1001',
      pin: '1234',
      openDate: today,
      permission: 'open_register',
    );
    expect(login['register_session'], isNull);
  });

  test('ジャーナル: すべての種類の記録を開ける', () async {
    await authenticate('1001', 'view_journal');
    final list = await JournalApi.fetchList(
      employeeId: employees['1001']!,
      date: today,
    );
    final entries = (list['entries'] as List).cast<Json>();
    expect(
      entries.map((e) => e['entry_type']).toSet(),
      JournalTypes.labels.keys.toSet(),
    );
    for (final e in entries) {
      final detail = await JournalApi.fetchDetail(
        employeeId: employees['1001']!,
        id: e['id'] as int,
      );
      final entry = detail['entry'] as Json;
      final receipt = entry['receipt'] as Json?;
      final hasReceipt = const {'sale', 'refund'}.contains(e['entry_type']);
      expect(receipt != null, hasReceipt, reason: '${e['entry_type']}');
      if (receipt == null) continue;
      final text = ReceiptLayout.lines(receipt).map((l) => l.text).join('\n');
      expect(text, isNot(contains('null')));
      expect(receipt['reconstructed'], isNull);
    }
  });
}
