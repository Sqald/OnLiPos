// 一覧選択方式の売上登録画面（バーコードスキャンではなく、商品/セット一覧から
// タップして数量を増減させるUI）。商品タブとセット商品タブを切り替えて操作する。
//
// 商品が多くても重くならないよう、商品は端末の DB から 100 件ずつ読み、
// 選んだ商品だけをカート（_cart）に持つ。カテゴリは「食品 → 精肉」のように階層でたどれ、
// 一覧を大きいボタンの並び（タイル）に切り替えられる（端末ごとに覚える）。
import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:onlipos/ui/app_session.dart';
import 'package:onlipos/ui/common.dart';
import 'package:onlipos/ui/scanner_buffer.dart';
import 'package:onlipos/ui/app_theme.dart';
import 'package:onlipos/ui/app_header.dart';
import 'package:onlipos/sale/cart_panel.dart';
import 'package:onlipos/storage/secure_store.dart';
import 'package:onlipos/login/operator_input_view.dart';
import 'package:onlipos/product/catalog_service.dart';
import 'package:onlipos/product/product.dart';
import 'package:onlipos/product/product_image.dart';
import 'package:onlipos/product/product_repository.dart';
import 'package:onlipos/sale/cart_pricing.dart';
import 'package:onlipos/sale/hold_actions.dart';
import 'package:onlipos/sale/option_select_dialog.dart';
import 'package:onlipos/sale/payment_view.dart';
import 'package:onlipos/sale/instore_barcode.dart';
import 'package:onlipos/sale/weight_input_dialog.dart';
import 'package:onlipos/sale/sale_item.dart';
import 'package:onlipos/sale/price_edit_dialog.dart';
import 'package:onlipos/sale/transfer_order_api.dart';
import 'package:onlipos/ui/key_bindings.dart';
import 'package:onlipos/ui/text_entry.dart';

// ─── ウィジェット ─────────────────────────────────────────────────

class SaleListView extends StatefulWidget {
  final String operatorName;
  final int operatorId;

  /// 飲食店モードでは、一覧からの会計は卓に結び付かない「持ち帰り（卓なし）」と見出しに出す
  final String storeMode;

  const SaleListView({
    super.key,
    required this.operatorName,
    required this.operatorId,
    this.storeMode = 'standard',
  });

  @override
  State<SaleListView> createState() => _SaleListViewState();
}

class _SaleListViewState extends State<SaleListView>
    with SingleTickerProviderStateMixin {
  static const _pageSize = 100;
  static const _tilesKey = 'ListViewTiles';
  static const _storage = SecureStore();

  final ProductRepository _repo = ProductRepository();
  final TextEditingController _searchController = TextEditingController();

  // 選んだ商品（新しいものが先）。セット商品は _bundleItems の数量で持つ
  final List<ScannedItem> _cart = [];
  // いま見せている商品（_pageSize 件ずつ読み足す）
  List<ScannedItem> _pageItems = [];
  bool _hasMore = false;
  bool _loadingMore = false;
  int _offsetLoaded = 0;
  int _loadToken = 0;
  Timer? _searchDebounce;

  List<ScannedItem> _bundleItems = [];
  List<ProductCategory> _categories = [];
  // たどっているカテゴリ（空 = すべて）
  final List<ProductCategory> _path = [];
  bool _tiles = false;

  bool _isLoading = true;
  late TabController _tabController;
  String _posRole = 'standard';

  bool get _isClient => _posRole == 'client';

  // 自動値引き・税の端数処理の設定
  CartPricing _pricing = const CartPricing();
  static const bool _eatIn = false;

  bool _holding = false;

  // 保留は飲食店モード（卓で預かる）と練習中以外で使える
  bool get _canHold =>
      widget.storeMode != 'restaurant' && !AppSession.instance.training;

  String get _query => _searchController.text.trim();

  // 数量が1以上の行（これがそのままカートになる）
  List<ScannedItem> get _cartItems => [
    ..._cart.where((i) => i.quantity > 0),
    ..._bundleItems.where((i) => i.quantity > 0),
  ];

  CartQuote get _quote => _pricing.quote(_cartItems);
  int get _totalItems => _quote.itemCount;
  int get _totalAmount => _quote.total;
  int get _totalTax => _quote.tax;

  List<ScannedItem> get _filteredBundles {
    final q = _query.toLowerCase();
    if (q.isEmpty) return _bundleItems;
    return _bundleItems
        .where(
          (i) =>
              i.product.name.toLowerCase().contains(q) ||
              i.product.code.toLowerCase().contains(q),
        )
        .toList();
  }

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 2, vsync: this);
    _searchController.addListener(_onSearchChanged);
    _loadPosRole();
    KeyBindings.instance.load();
    _loadData();
  }

  Future<void> _loadPosRole() async {
    final role = await _storage.read(key: 'PosRole') ?? 'standard';
    if (mounted) setState(() => _posRole = role);
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _tabController.dispose();
    _searchController.dispose();
    super.dispose();
  }

  // 設定・カテゴリ・セット商品を読み、最初のページを読む
  Future<void> _loadData() async {
    final pricing = await CatalogService.instance.cartPricing();
    final categories = await CatalogService.instance.categories();
    final tiles = await _storage.read(key: _tilesKey) == 'true';
    final bundles = await _repo.getAllBundles();
    final List<ScannedItem> bundleItems = [];
    for (final b in bundles) {
      final item = await _repo.bundleItem(b, quantity: 0);
      if (item != null) bundleItems.add(item);
    }

    if (!mounted) return;
    setState(() {
      _pricing = pricing;
      _categories = [...categories]
        ..sort((a, b) {
          final order = a.displayOrder.compareTo(b.displayOrder);
          return order != 0 ? order : a.name.compareTo(b.name);
        });
      _tiles = tiles;
      _bundleItems = bundleItems;
      _isLoading = false;
    });
    await _reload();
  }

  // ─── 商品の読み込み（ページ単位） ───────────────────────────

  void _onSearchChanged() {
    setState(() {});
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 250), _reload);
  }

  /// いま見ているカテゴリと、その下のすべてのカテゴリ（null = すべての商品）
  Set<int>? get _categoryIds {
    if (_path.isEmpty) return null;
    final ids = <int>{_path.last.id};
    var added = true;
    while (added) {
      added = false;
      for (final c in _categories) {
        if (c.parentId != null && ids.contains(c.parentId) && ids.add(c.id)) {
          added = true;
        }
      }
    }
    return ids;
  }

  List<ProductCategory> get _childCategories {
    final parent = _path.isEmpty ? null : _path.last.id;
    return _categories.where((c) => c.parentId == parent).toList();
  }

  Future<void> _reload() async {
    final token = ++_loadToken;
    final products = await _repo.browse(
      query: _query,
      categoryIds: _categoryIds,
      limit: _pageSize,
    );
    if (!mounted || token != _loadToken) return;
    setState(() {
      _pageItems = _groupVariants(_displayItems(products));
      _hasMore = products.length == _pageSize;
      _offsetLoaded = products.length;
    });
  }

  Future<void> _loadMore() async {
    if (_loadingMore || !_hasMore) return;
    _loadingMore = true;
    final token = _loadToken;
    final products = await _repo.browse(
      query: _query,
      categoryIds: _categoryIds,
      limit: _pageSize,
      offset: _offsetLoaded,
    );
    _loadingMore = false;
    if (!mounted || token != _loadToken) return;
    setState(() {
      final shown = _pageItems.map((i) => i.product.variantGroup).toSet();
      _pageItems = [
        ..._pageItems,
        ..._groupVariants(_displayItems(products)).where(
          (i) =>
              i.product.variantGroup == null ||
              shown.add(i.product.variantGroup),
        ),
      ];
      _hasMore = products.length == _pageSize;
      _offsetLoaded += products.length;
    });
  }

  // 一覧に見せる行（タイムセールの価格を反映する）
  List<ScannedItem> _displayItems(List<Product> products) {
    final items = products
        .map((p) => ScannedItem(product: p, quantity: 0, eatIn: _eatIn))
        .toList();
    _pricing.quote(items);
    return items;
  }

  // 同じバリエーショングループは1行にまとめる
  List<ScannedItem> _groupVariants(Iterable<ScannedItem> items) {
    final shown = <String>{};
    return items.where((i) {
      final group = i.product.variantGroup;
      return group == null || shown.add(group);
    }).toList();
  }

  void _openCategory(ProductCategory? category, {int? depth}) {
    setState(() {
      if (depth != null) {
        _path.removeRange(depth, _path.length);
      } else if (category != null) {
        _path.add(category);
      }
    });
    _reload();
  }

  Future<void> _setTiles(bool tiles) async {
    setState(() => _tiles = tiles);
    try {
      await _storage.write(key: _tilesKey, value: '$tiles');
    } catch (_) {}
  }

  // ─── カートの操作 ───────────────────────────────────────────

  // バーコードを読み取ったら、その商品を1つ足す（検索欄に入力しているときを除く）
  late final _scanner = ScannerBuffer(_onScan);

  Future<void> _onScan(String code) async {
    final product = await _repo.findProductByCode(code);
    if (!mounted) return;
    if (product != null) {
      return _addProduct(
        ScannedItem(product: product, quantity: 0, eatIn: _eatIn),
        chooseVariant: false,
      );
    }
    // 量り売りの値付けラベルは、ラベルの価格で1点ずつ別の行に加える
    final labelItem = await InstoreBarcode.lookup(code, _repo, eatIn: _eatIn);
    if (!mounted) return;
    if (labelItem != null) return _insertRow(labelItem);
    final bundle = _bundleItems.where((i) => i.bundleCode == code).firstOrNull;
    if (bundle != null) {
      setState(() => bundle.quantity++);
      return;
    }
    showMessage(context, '商品が見つかりません（$code）', MessageType.error);
  }

  // 設定で割り当てたキーの操作
  void _runKeyAction(String action) {
    final code = KeyAction.productCode(action);
    if (code != null) {
      _onScan(code);
      return;
    }
    switch (action) {
      case KeyAction.subtotal when _totalItems > 0:
        _isClient ? _transferToHost() : _subtotal();
      case KeyAction.clear when _totalItems > 0:
        _allClear();
      case KeyAction.hold when _canHold:
        _holdOrRecall();
      case KeyAction.back:
        _leave();
    }
  }

  // カートが空なら保留を呼び出し、商品があれば保留にする
  Future<void> _holdOrRecall() async {
    // 続けて押されても、同じ商品を2回保留しない
    if (_holding) return;
    _holding = true;
    try {
      final cart = _cartItems;
      if (cart.isEmpty) {
        final items = await recallHold(context);
        if (items != null && mounted) _restore(items);
        return;
      }
      await saveHold(
        context,
        operatorName: widget.operatorName,
        operatorId: widget.operatorId,
        items: cart,
        totalAmount: _totalAmount,
        details: _quote.receiptDetails,
      );
      if (mounted) _clearCart();
    } finally {
      _holding = false;
    }
  }

  // 呼び出した商品をカートに戻す。セットはセットのタブの数量にする
  void _restore(List<ScannedItem> items) {
    setState(() {
      for (final item in items) {
        final bundle = item.isBundle && item.overridePrice == null
            ? _bundleItems
                  .where((b) => b.bundleCode == item.bundleCode)
                  .firstOrNull
            : null;
        if (bundle != null) {
          bundle.quantity += item.quantity;
        } else {
          _cart.add(item);
        }
      }
    });
  }

  // 値段を変えていない、ふつうの行
  ScannedItem? _regularRow(Product product) => _cart
      .where((i) => i.product.id == product.id && !_isExtraRow(i))
      .firstOrNull;

  int _quantityOf(Product product) => _regularRow(product)?.quantity ?? 0;

  Future<void> _addProduct(
    ScannedItem selected, {
    bool chooseVariant = true,
  }) async {
    var product = selected.product;
    // バリエーション（色・サイズなど）のある商品は、選んでから登録する
    if (chooseVariant && product.variantGroup != null) {
      final chosen = await _chooseVariant(product);
      if (chosen == null || !mounted) return;
      product = chosen;
    }
    // 量り売り・オプションのある商品は、入力内容ごとに別の行として加える
    if (product.soldByWeight) {
      final grams = await showDialog<int>(
        context: context,
        builder: (_) => WeightInputDialog(product: product),
      );
      if (grams == null) return;
      return _insertRow(
        ScannedItem(product: product, weightGrams: grams, eatIn: _eatIn),
      );
    }
    if (product.optionGroups.isNotEmpty) {
      final options = await showOptionSelectDialog(context, product);
      if (options == null) return;
      if (options.isNotEmpty) {
        return _insertRow(
          ScannedItem(product: product, options: options, eatIn: _eatIn),
        );
      }
    }
    if (!mounted) return;
    setState(() {
      final row = _regularRow(product);
      if (row != null) {
        row.quantity++;
      } else {
        _cart.insert(0, ScannedItem(product: product, eatIn: _eatIn));
      }
    });
  }

  Future<Product?> _chooseVariant(Product product) async {
    final variants = await _repo.findByVariantGroup(product.variantGroup!);
    if (!mounted) return null;
    if (variants.length <= 1) return variants.firstOrNull ?? product;
    final items = _displayItems(variants);
    return showDialog<Product>(
      context: context,
      builder: (ctx) => SimpleDialog(
        title: Text(product.variantGroup!),
        children: [
          for (final v in items)
            SimpleDialogOption(
              onPressed: () => Navigator.pop(ctx, v.product),
              child: Text(
                '${v.product.variantName ?? v.product.name}　${yen(v.price)}',
              ),
            ),
        ],
      ),
    );
  }

  void _insertRow(ScannedItem item) {
    if (!mounted) return;
    setState(() => _cart.insert(0, item));
  }

  // 追加で作った行（価格変更・量り売り・オプション・値付けラベル）か
  bool _isExtraRow(ScannedItem item) =>
      item.isBundle ||
      item.overridePrice != null ||
      item.weightGrams != null ||
      item.options.isNotEmpty ||
      item.labelBarcode != null;

  void _clearCart() {
    setState(() {
      _cart.clear();
      for (final item in _bundleItems) {
        item.quantity = 0;
      }
    });
  }

  void _decrement(ScannedItem? row) {
    if (row == null || row.quantity <= 0) return;
    setState(() {
      row.quantity--;
      if (row.quantity == 0) _cart.remove(row);
    });
  }

  // 価格変更ダイアログで選んだ価格の商品を追加する（元価格と同額なら通常行に統合）
  Future<void> _addCustomPriceItem(Product product) async {
    final result = await showDialog<({int price, String? reason})>(
      context: context,
      builder: (ctx) => PriceEditDialog(
        product: product,
        basePrice: product.basePrice(_eatIn),
      ),
    );

    if (result == null || !mounted) return;
    final newPrice = result.price;

    if (newPrice == product.basePrice(_eatIn)) {
      // 元の価格と同じなら通常の行のカウンタを上げる
      await _addProduct(
        ScannedItem(product: product, quantity: 0, eatIn: _eatIn),
        chooseVariant: false,
      );
      return;
    }

    setState(() {
      // 同じ商品・同じ価格のカスタムアイテムが既にあればそのカウンタを上げる
      final existing = _cart
          .where(
            (i) => i.product.id == product.id && i.overridePrice == newPrice,
          )
          .firstOrNull;
      if (existing != null) {
        existing.quantity++;
      } else {
        _cart.insert(
          0,
          ScannedItem(
            product: product,
            overridePrice: newPrice,
            discountReason: result.reason,
            eatIn: _eatIn,
            quantity: 1,
          ),
        );
      }
    });
  }

  // 選んだ商品をすべて取り消す（担当者はそのまま続けて会計できる）
  Future<void> _allClear() async {
    if (_totalItems == 0) return;
    final ok = await confirm(
      context,
      title: '商品をすべて取り消しますか？',
      message: '選んだ$_totalItems点を取り消します。',
      okLabel: 'すべて取り消す',
      danger: true,
    );
    if (ok && mounted) _clearCart();
  }

  // 商品が残っているときは、消えることを確認してから画面を離れる
  Future<bool> _confirmLeave() async {
    if (_totalItems == 0) return true;
    return confirm(
      context,
      title: '会計をやめますか？',
      message: '選んだ$_totalItems点は取り消されます。',
      okLabel: '会計をやめる',
      cancelLabel: '会計を続ける',
      danger: true,
    );
  }

  Future<void> _leave() async {
    if (await _confirmLeave() && mounted) Navigator.of(context).pop();
  }

  Future<void> _changeOperator() async {
    if (!await _confirmLeave() || !mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(
        builder: (_) => const OperatorInputView(isListView: true),
      ),
    );
  }

  // 選択中の商品・セットから明細を組み立て、決済画面へ遷移する
  Future<void> _subtotal() async {
    final cart = _cartItems;
    if (cart.isEmpty) return;

    if (!mounted) return;
    final result = await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (context) => PaymentView(
          operatorName: widget.operatorName,
          operatorId: widget.operatorId,
          items: cart,
          pricing: _pricing,
        ),
      ),
    );

    if (result == true) _clearCart();
    // 商品マスタが更新されたら、新しい価格で選び直してもらう
    if (result == 'master_updated') {
      _clearCart();
      await _loadData();
    }
  }

  // ─── クライアントモード：ホストへ転送 ────────────────────────
  Future<void> _transferToHost() async {
    if (AppSession.instance.training) {
      showMessage(
        context,
        '練習中はホスト機へ送れません（練習の会計はこの端末で行います）',
        MessageType.error,
      );
      return;
    }
    final items = _cartItems;

    if (items.isEmpty) {
      showMessage(context, '転送する商品がありません', MessageType.error);
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('ホスト機に送りますか？'),
        content: Text(
          '$_totalItems点　${yen(_totalAmount)}\n\n'
          'ホスト機のレジに送り、この画面の商品を空にします。',
        ),
        actions: [
          OutlinedButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('やめる'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: const Color(0xFF2D89EF),
              foregroundColor: Colors.white,
            ),
            child: const Text('送る'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final capturedTotal = _totalAmount;

    try {
      final transferId = await TransferOrderApi.createTransfer(
        operatorName: widget.operatorName,
        operatorId: widget.operatorId,
        totalAmount: capturedTotal,
        items: items,
      );
      _clearCart();
      if (mounted) {
        showMessage(context, '転送しました（転送ID: $transferId）', MessageType.success);
      }
    } catch (e) {
      if (mounted) {
        showMessage(context, '転送に失敗しました: $e', MessageType.error);
      }
    }
  }

  // ─── 表示 ───────────────────────────────────────────────────

  // 商品の行（値段・税率・数量）
  Widget _buildRow({
    required ScannedItem item,
    required int quantity,
    Widget? leading,
    required String detail,
    required VoidCallback onMinus,
    required VoidCallback onPlus,
    VoidCallback? onChangePrice,
    bool canAdd = true,
  }) {
    final changed = item.overridePrice != null;
    final selected = quantity > 0;
    return Card(
      color: selected ? AppColors.primarySoft : null,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: canAdd ? onPlus : null,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 10, 8),
          child: Row(
            children: [
              if (leading != null) ...[leading, const SizedBox(width: 12)],
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      _rowName(item),
                      style: const TextStyle(
                        fontSize: 17,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Wrap(
                      spacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        if (changed)
                          Text(
                            yen(item.product.price),
                            style: const TextStyle(
                              decoration: TextDecoration.lineThrough,
                              color: AppColors.muted,
                            ),
                          ),
                        Text(
                          yen(item.price),
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                            color: changed ? AppColors.danger : null,
                          ),
                        ),
                        Text(
                          detail,
                          style: const TextStyle(
                            fontSize: 14,
                            color: AppColors.secondary,
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              if (onChangePrice != null)
                IconButton(
                  icon: const Icon(Icons.sell_outlined),
                  tooltip: '値段を変えて登録',
                  onPressed: onChangePrice,
                ),
              QuantityStepper(
                quantity: quantity,
                onMinus: selected ? onMinus : null,
                onPlus: canAdd ? onPlus : null,
              ),
              SizedBox(
                width: 92,
                child: Text(
                  selected ? yen(item.price * quantity) : '',
                  textAlign: TextAlign.right,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _rowName(ScannedItem item) {
    final name = item.product.variantGroup != null && item.quantity == 0
        ? item.product.variantGroup!
        : item.product.name;
    if (item.options.isNotEmpty) {
      return '$name（${item.options.map((o) => o.name).join('・')}）';
    }
    if (item.weightGrams != null) return '$name（${item.weightGrams}g）';
    if (item.labelBarcode != null) return '$name（値付けラベル）';
    // 選んだ色・サイズが、商品名だけでは分からないときは添える
    final variant = item.product.variantName;
    if (item.quantity > 0 && variant != null && !name.contains(variant)) {
      return '$name（$variant）';
    }
    return name;
  }

  // 大きいボタン（タイル）。長押しで値段を変えて登録する
  Widget _buildTile(ScannedItem item) {
    // 色・サイズ違いのまとめタイルは数を出さない（選んだ商品は上の行に出る）
    final quantity = item.product.variantGroup != null
        ? 0
        : _quantityOf(item.product);
    final selected = quantity > 0;
    return Card(
      color: selected ? AppColors.primarySoft : null,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => _addProduct(item),
        onLongPress: item.product.variantGroup != null
            ? null
            : () => _addCustomPriceItem(item.product),
        child: Padding(
          padding: const EdgeInsets.all(10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Text(
                  _rowName(item),
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      yen(item.price),
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  if (selected)
                    InkWell(
                      onTap: () => _decrement(_regularRow(item.product)),
                      child: StatusBadge(
                        '$quantity 点　−',
                        type: MessageType.info,
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  // カテゴリの階層（上の段に戻るボタンと、下のカテゴリの大きいボタン）
  Widget _buildCategoryBar() {
    final children = _childCategories;
    if (_categories.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              TextButton.icon(
                onPressed: _path.isEmpty
                    ? null
                    : () => _openCategory(null, depth: 0),
                icon: const Icon(Icons.apps),
                label: const Text('すべて'),
              ),
              for (var i = 0; i < _path.length; i++) ...[
                const Icon(Icons.chevron_right, color: AppColors.muted),
                TextButton(
                  onPressed: i == _path.length - 1
                      ? null
                      : () => _openCategory(null, depth: i + 1),
                  child: Text(_path[i].name),
                ),
              ],
            ],
          ),
          if (children.isNotEmpty)
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final c in children)
                  SizedBox(
                    height: 56,
                    child: OutlinedButton.icon(
                      onPressed: () => _openCategory(c),
                      icon: const Icon(Icons.folder_outlined),
                      label: Text(c.name, style: const TextStyle(fontSize: 17)),
                    ),
                  ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildProductTab() {
    // 下の一覧に数量が出ない行は、上に並べて見えるようにし、取り消せるようにする
    // （色・サイズ違い、価格変更など、検索やカテゴリで一覧にない商品）
    final inline = {
      for (final i in _pageItems)
        if (i.product.variantGroup == null) i.product.id,
    };
    final pinned = _cart
        .where((i) => _isExtraRow(i) || !inline.contains(i.product.id))
        .toList();
    return CustomScrollView(
      slivers: [
        SliverToBoxAdapter(child: _buildCategoryBar()),
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
          sliver: SliverList.separated(
            itemCount: pinned.length,
            separatorBuilder: (_, _) => const SizedBox(height: 8),
            itemBuilder: (context, index) {
              final item = pinned[index];
              return _buildRow(
                item: item,
                quantity: item.quantity,
                detail: '税${item.product.taxRate}%　${item.product.code}',
                canAdd: item.weightGrams == null && item.labelBarcode == null,
                onMinus: () => _decrement(item),
                onPlus: () => setState(() => item.quantity++),
              );
            },
          ),
        ),
        if (_pageItems.isEmpty)
          SliverFillRemaining(hasScrollBody: false, child: _noResult('商品'))
        else if (_tiles)
          SliverPadding(
            padding: const EdgeInsets.all(12),
            sliver: SliverGrid.builder(
              gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                maxCrossAxisExtent: 180,
                mainAxisExtent: 110,
                crossAxisSpacing: 8,
                mainAxisSpacing: 8,
              ),
              itemCount: _pageItems.length,
              itemBuilder: (context, index) {
                _maybeLoadMore(index);
                return _buildTile(_pageItems[index]);
              },
            ),
          )
        else
          SliverPadding(
            padding: const EdgeInsets.all(12),
            sliver: SliverList.separated(
              itemCount: _pageItems.length,
              separatorBuilder: (_, _) => const SizedBox(height: 8),
              itemBuilder: (context, index) {
                _maybeLoadMore(index);
                final item = _pageItems[index];
                final row = _regularRow(item.product);
                final grouped = item.product.variantGroup != null;
                return _buildRow(
                  item: item,
                  quantity: grouped ? 0 : (row?.quantity ?? 0),
                  leading: item.product.imageVersion == null
                      ? null
                      : ProductImage(product: item.product),
                  detail: grouped
                      ? '色・サイズを選ぶ'
                      : '税${item.product.taxRate}%　${item.product.code}',
                  onChangePrice: grouped
                      ? null
                      : () => _addCustomPriceItem(item.product),
                  onMinus: () => _decrement(row),
                  onPlus: () => _addProduct(item),
                );
              },
            ),
          ),
        if (_hasMore)
          const SliverToBoxAdapter(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Center(child: CircularProgressIndicator()),
            ),
          ),
      ],
    );
  }

  // 終わりに近づいたら、続きを読む
  void _maybeLoadMore(int index) {
    if (_hasMore && !_loadingMore && index >= _pageItems.length - 20) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _loadMore());
    }
  }

  Widget _buildBundleTab() {
    final bundles = _filteredBundles;
    if (bundles.isEmpty) return _noResult('セット商品');
    return ListView.separated(
      padding: const EdgeInsets.all(12),
      itemCount: bundles.length,
      separatorBuilder: (_, _) => const SizedBox(height: 8),
      itemBuilder: (context, index) {
        final item = bundles[index];
        return _buildRow(
          item: item,
          quantity: item.quantity,
          leading: const StatusBadge('セット', type: MessageType.warning),
          detail: '${item.components.length}点セット　${item.product.code}',
          onMinus: () => setState(() {
            if (item.quantity > 0) item.quantity--;
          }),
          onPlus: () => setState(() => item.quantity++),
        );
      },
    );
  }

  Widget _noResult(String kind) {
    final searching = _query.isNotEmpty;
    final inCategory = _path.isNotEmpty && kind == '商品';
    return EmptyState(
      icon: searching ? Icons.search_off : Icons.inventory_2_outlined,
      title: searching
          ? '見つかりませんでした'
          : inCategory
          ? 'このカテゴリの商品はありません'
          : '$kindが登録されていません',
      message: searching
          ? '別の言葉で探してみてください'
          : inCategory
          ? '上のカテゴリを選んでください'
          : '管理画面で登録してから、「設定」の「商品データを更新」を押してください',
      action: searching
          ? OutlinedButton(
              onPressed: _searchController.clear,
              child: const Text('すべて表示する'),
            )
          : null,
    );
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _leave();
      },
      child: Focus(
        autofocus: true,
        onKeyEvent: (_, event) {
          final action = KeyBindings.instance.actionFor(event);
          if (action == null) return _scanner.handle(event);
          _runKeyAction(action);
          return KeyEventResult.handled;
        },
        child: Scaffold(
          appBar: AppHeader(
            widget.storeMode == 'restaurant'
                ? 'お会計（一覧から選ぶ・持ち帰り／卓なし）'
                : 'お会計（一覧から選ぶ）',
            subtitle: '担当: ${widget.operatorName}',
            onBack: _leave,
            actions: [
              IconButton.outlined(
                tooltip: _tiles ? '一覧で表示する' : '大きいボタンで表示する',
                onPressed: () => _setTiles(!_tiles),
                icon: Icon(_tiles ? Icons.view_list : Icons.grid_view),
              ),
              IconButton.outlined(
                tooltip: '担当者を変える',
                onPressed: _changeOperator,
                icon: const Icon(Icons.manage_accounts_outlined),
              ),
            ],
          ),
          body: _isLoading
              ? const Center(child: CircularProgressIndicator())
              : LayoutBuilder(
                  builder: (context, box) => Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Expanded(
                        child: Column(
                          children: [
                            Container(
                              color: AppColors.surface,
                              padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
                              child: Column(
                                children: [
                                  TextEntry(
                                    controller: _searchController,
                                    decoration: InputDecoration(
                                      hintText: '商品名・商品コードで探す',
                                      prefixIcon: const Icon(Icons.search),
                                      contentPadding: EdgeInsets.zero,
                                      suffixIcon: _query.isNotEmpty
                                          ? IconButton(
                                              tooltip: '入力を消す',
                                              icon: const Icon(Icons.clear),
                                              onPressed:
                                                  _searchController.clear,
                                            )
                                          : null,
                                    ),
                                  ),
                                  TabBar(
                                    controller: _tabController,
                                    tabs: [
                                      const Tab(text: '商品'),
                                      Tab(
                                        text: 'セット（${_filteredBundles.length}）',
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                            Expanded(
                              child: TabBarView(
                                controller: _tabController,
                                children: [
                                  _buildProductTab(),
                                  _buildBundleTab(),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      SizedBox(
                        width: (box.maxWidth * 0.34).clamp(250, 380),
                        child: CartSummaryPanel(
                          itemCount: _totalItems,
                          total: _totalAmount,
                          tax: _totalTax,
                          promotionDiscount: _quote.promotionDiscount,
                          primaryLabel: _isClient ? 'ホスト機へ送る' : 'お会計へ',
                          primaryIcon: _isClient ? Icons.send : Icons.payments,
                          onPrimary: _totalItems == 0
                              ? null
                              : (_isClient ? _transferToHost : _subtotal),
                          actions: [
                            if (_canHold)
                              (
                                icon: _totalItems == 0
                                    ? Icons.unarchive_outlined
                                    : Icons.pause_circle_outline,
                                label: _totalItems == 0 ? '保留を呼び出す' : '保留する',
                                onTap: _holdOrRecall,
                              ),
                            (
                              icon: Icons.delete_sweep_outlined,
                              label: 'すべて取り消す',
                              onTap: _totalItems == 0 ? null : _allClear,
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
        ),
      ),
    );
  }
}
