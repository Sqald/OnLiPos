import 'dart:convert';

import 'package:sqflite/sqflite.dart';
import 'package:onlipos/product/database_service.dart';

import 'sale_item.dart';

/// 飲食店モード用：テーブルごとのスキャン済み商品を端末に保持するシングルトン。
/// サーバーに保存できなかったときの控えで、アプリを再起動しても残る
/// （端末の SQLite `catalog_meta` に JSON で保存。保存に失敗してもメモリには残る）。
/// 使う前に [ensureLoaded] を呼ぶ。
class TableOrderStore {
  static final TableOrderStore _instance = TableOrderStore._internal();
  factory TableOrderStore() => _instance;
  TableOrderStore._internal();

  static const _key = 'table_orders';

  final Map<String, List<ScannedItem>> _orders = {};
  Future<void>? _loading;

  /// 端末に保存した卓の注文を一度だけ読み込む（読めなくても空で続ける）。
  Future<void> ensureLoaded() => _loading ??= _load();

  Future<void> _load() async {
    try {
      final db = await DatabaseService.instance.database;
      final rows = await db.query(
        'catalog_meta',
        columns: ['value'],
        where: 'key = ?',
        whereArgs: [_key],
      );
      if (rows.isEmpty) return;
      final data = jsonDecode(rows.first['value'] as String) as Map;
      data.forEach((table, items) {
        // 読み込み中に増えた卓はメモリ側を優先する
        _orders.putIfAbsent(
          table as String,
          () => (items as List)
              .map((e) => ScannedItem.fromJson(e as Map<String, dynamic>))
              .toList(),
        );
      });
    } catch (_) {
      // 保存場所が使えない・壊れているときは、メモリだけで動く
    }
  }

  Future<void> _persist() async {
    try {
      final db = await DatabaseService.instance.database;
      if (_orders.isEmpty) {
        await db.delete('catalog_meta', where: 'key = ?', whereArgs: [_key]);
        return;
      }
      await db.insert('catalog_meta', {
        'key': _key,
        'value': jsonEncode(
          _orders.map(
            (t, items) => MapEntry(t, items.map((e) => e.toJson()).toList()),
          ),
        ),
      }, conflictAlgorithm: ConflictAlgorithm.replace);
    } catch (_) {
      // 保存できなくてもメモリには残っている
    }
  }

  /// 指定テーブルのアイテム一覧を返す（コピー）。存在しない場合は空リスト。
  List<ScannedItem> getItems(String tableNumber) {
    final items = _orders[tableNumber];
    if (items == null) return [];
    return items.map((e) => e.copy()).toList();
  }

  /// 指定テーブルのアイテムを保存する。空の場合はエントリを削除する。
  void saveItems(String tableNumber, List<ScannedItem> items) {
    if (items.isEmpty) {
      _orders.remove(tableNumber);
    } else {
      _orders[tableNumber] = items.map((e) => e.copy()).toList();
    }
    _persist();
  }

  /// 指定テーブルのデータを削除する（会計完了・全消去時）。
  void clearTable(String tableNumber) {
    if (_orders.remove(tableNumber) != null) _persist();
  }

  /// 注文中（アイテムがある）テーブル番号の一覧を返す。
  List<String> get activeTables => List.unmodifiable(_orders.keys.toList());

  bool hasItems(String tableNumber) {
    final items = _orders[tableNumber];
    return items != null && items.isNotEmpty;
  }
}
