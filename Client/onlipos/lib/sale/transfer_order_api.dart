// ホスト/クライアントモード用：クライアント機からホスト機へ会計を転送する
// サーバー上の転送注文 API ラッパー。転送の作成・一覧取得・受け取り（削除）を提供する。
import 'dart:convert';

import 'package:onlipos/api/pos_api_client.dart';
import 'package:onlipos/sale/sale_item.dart';

/// ホスト/クライアントモード用の転送注文（一覧表示向け、アイテムなし）
class TransferOrderEntry {
  final int id;
  final String operatorName;
  final int operatorId;
  final int totalAmount;
  final int itemCount;
  final String? tableNumber;
  final DateTime createdAt;

  TransferOrderEntry({
    required this.id,
    required this.operatorName,
    required this.operatorId,
    required this.totalAmount,
    required this.itemCount,
    this.tableNumber,
    required this.createdAt,
  });

  factory TransferOrderEntry.fromJson(Map<String, dynamic> json) {
    return TransferOrderEntry(
      id: json['id'] as int,
      operatorName: json['operator_name'] as String,
      operatorId: json['operator_id'] as int,
      totalAmount: json['total_amount'] as int,
      itemCount: json['item_count'] as int,
      tableNumber: json['table_number'] as String?,
      createdAt: DateTime.parse(json['created_at'] as String),
    );
  }
}

/// ホストが受け取った転送注文（アイテム込み）
class ClaimedTransferOrder {
  final int id;
  final String operatorName;
  final int operatorId;
  final int totalAmount;
  final String? tableNumber;
  final List<ScannedItem> items;

  ClaimedTransferOrder({
    required this.id,
    required this.operatorName,
    required this.operatorId,
    required this.totalAmount,
    this.tableNumber,
    required this.items,
  });
}

class TransferOrderApi {
  /// 店舗内共有データの操作は短めのタイムアウトで打ち切る
  static const _timeout = Duration(seconds: 5);

  /// 未処理の転送注文一覧を取得（ホスト待ち受け用）
  static Future<List<TransferOrderEntry>> getAllTransfers() async {
    final response = await PosApiClient.send(
      'GET',
      '/api/v1/transfer_orders',
      timeout: _timeout,
    );
    if (response.statusCode != 200) {
      throw Exception('HTTP ${response.statusCode}');
    }
    final json = jsonDecode(response.body) as Map<String, dynamic>;
    final list = (json['transfer_orders'] as List<dynamic>);
    return list
        .map((e) => TransferOrderEntry.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  /// クライアント機からホストへ転送注文を作成する。返り値は転送ID
  static Future<int> createTransfer({
    required String operatorName,
    required int operatorId,
    required int totalAmount,
    required List<ScannedItem> items,
    String? tableNumber,
  }) async {
    final response = await PosApiClient.send(
      'POST',
      '/api/v1/transfer_orders',
      body: {
        'transfer_order': {
          'operator_name': operatorName,
          'operator_id': operatorId,
          'total_amount': totalAmount,
          'table_number': tableNumber,
          'items': items.map((e) => e.toJson()).toList(),
        },
      },
      timeout: _timeout,
    );
    if (response.statusCode != 201) {
      throw Exception('HTTP ${response.statusCode}');
    }
    final json = jsonDecode(response.body) as Map<String, dynamic>;
    return json['id'] as int;
  }

  /// ホスト機が転送注文を受け取る（「受け取り中」になり、会計が終わったら [complete] で消す）
  static Future<ClaimedTransferOrder> claimTransfer(int id) async {
    final response = await PosApiClient.send(
      'DELETE',
      '/api/v1/transfer_orders/$id',
      query: const {'claim': '1'},
      timeout: _timeout,
    );
    if (response.statusCode == 409) {
      throw Exception('ほかの端末が受け取っています');
    }
    if (response.statusCode != 200) {
      throw Exception('HTTP ${response.statusCode}');
    }
    final json = jsonDecode(response.body) as Map<String, dynamic>;
    final order = json['transfer_order'] as Map<String, dynamic>;
    final rawItems = (order['items'] as List<dynamic>);
    return ClaimedTransferOrder(
      id: order['id'] as int,
      operatorName: order['operator_name'] as String,
      operatorId: order['operator_id'] as int,
      totalAmount: order['total_amount'] as int,
      tableNumber: order['table_number'] as String?,
      items: rawItems
          .map((e) => ScannedItem.fromJson(e as Map<String, dynamic>))
          .toList(),
    );
  }

  /// 受け取った転送の会計が終わった（サーバーから消す）。失敗しても会計には影響しない
  static Future<void> complete(int id) =>
      _post('/api/v1/transfer_orders/$id/complete');

  /// 会計をやめた（ほかの端末が受け取れるように戻す）
  static Future<void> release(int id) =>
      _post('/api/v1/transfer_orders/$id/release');

  static Future<void> _post(String path) async {
    try {
      await PosApiClient.send('POST', path, timeout: _timeout);
    } catch (_) {
      // 戻せなかった転送は、しばらくすると自動で一覧に戻る
    }
  }
}
