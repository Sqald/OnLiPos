/// 返品・返金処理用のAPIクライアント。レシート番号から対象の売上を検索し、
/// 返品内容をサーバーへ登録する。
library;

import 'package:onlipos/api/pos_api_client.dart';

class RefundApi {
  /// レシート番号で売上を取得（返品対象の会計）
  static Future<Map<String, dynamic>> getSaleByReceipt(String receiptNumber) {
    return PosApiClient.request(
      'GET',
      '/api/v1/refunds/sale_by_receipt',
      query: {'receipt_number': receiptNumber},
    );
  }

  /// 返す金額と内訳の初期値を、登録せずに調べる
  static Future<Map<String, dynamic>> quote({
    required String receiptNumber,
    required List<Map<String, dynamic>> details,
    required bool reissue,
  }) {
    return PosApiClient.request(
      'POST',
      '/api/v1/refunds/quote',
      body: {
        'receipt_number': receiptNumber,
        'details': details,
        if (reissue) 'mode': 'reissue',
      },
    );
  }

  /// 返品・返金を登録。details: [{ saledetail_id, quantity }, ...]
  /// payments はお客様に返す内訳。reissue は全額返金して残りを会計し直す
  static Future<Map<String, dynamic>> createRefund({
    required String receiptNumber,
    required List<int> employeeIds,
    required List<Map<String, dynamic>> details,
    List<({int method, int amount})>? payments,
    bool reissue = false,
    int? localNextReceiptSequence,
  }) {
    return PosApiClient.request(
      'POST',
      '/api/v1/refunds',
      body: {
        if (reissue) 'mode': 'reissue',
        'local_next_receipt_sequence': ?localNextReceiptSequence,
        if (payments != null)
          'payments': [
            for (final p in payments) {'method': p.method, 'amount': p.amount},
          ],
        'receipt_number': receiptNumber,
        'employee_ids': employeeIds,
        'details': details,
      },
    );
  }
}
