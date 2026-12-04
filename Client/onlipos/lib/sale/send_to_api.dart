// 会計データをサーバー（/api/v1/sales）へ送信するAPIクライアント。
// 通信断・タイムアウト時はオフラインキュー（OfflineSaleRepository）に保存し、
// ローカル採番したレシート番号を発行して後で再送する。
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:onlipos/storage/secure_store.dart';
import 'package:http/http.dart' as http;
import 'package:onlipos/api/pos_api_client.dart';
import 'package:onlipos/receipt/receipt_document.dart';
import 'package:onlipos/sale/offline_sale_repository.dart';
import 'package:onlipos/ui/app_session.dart';

class SentToApi {
  static const _storage = SecureStore();
  final OfflineSaleRepository _offlineRepo = OfflineSaleRepository();

  /// 通信できるときだけ使える決済手段（ポイント・掛売）
  static const onlineOnlyMethods = {4, 6};

  static const _noCredentialsMessage = '認証情報が見つかりません。ログインしてください。';

  // 接続情報が未設定の場合は「ログインしてください」の案内付きで例外にする
  static Future<http.Response> _post(String path, Object body) async {
    try {
      return await PosApiClient.send('POST', path, body: body);
    } on PosApiConfigException {
      throw Exception(_noCredentialsMessage);
    }
  }

  // 会計ごとの冪等キー（UUID v4）。タイムアウト後の再送でも同じ値を送ることで、
  // サーバー側で登録済みの会計と照合され、二重計上されない。
  static String newRequestId() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final hex = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
    return '${hex.substring(0, 8)}-${hex.substring(8, 12)}-'
        '${hex.substring(12, 16)}-${hex.substring(16, 20)}-${hex.substring(20)}';
  }

  // 登録成功（新規 201 / 冪等キーによる登録済み 200）のレスポンスか
  static bool _isRegistered(http.Response response) =>
      response.statusCode == 201 || response.statusCode == 200;

  /// 会計をサーバーに送信する。通信不可時はオフラインキューに保存してフォールバックする。
  ///
  /// [requestId] は会計ごとに1つ（再試行でも同じ値）。サーバーが冪等キーとして照合するため、
  /// 結果が分からないまま押し直しても二重計上されない。
  Future<Map<String, dynamic>> sendSale({
    String? requestId,
    Map<String, dynamic> saleOptions = const {},
    String? customerCode,
    bool ageVerified = false,
    required int totalAmount,
    int subtotalExTax = 0,
    int taxAmount = 0,
    required String receiptNumber,
    required int employeeId,
    required List<Map<String, dynamic>> details,
    required List<Map<String, dynamic>> payments,
    String? customerGender,
    String? customerAgeGroup,
    int? tenderedAmount,
    String? receiptNote,

    /// 通信できないときに印字する、この端末で作ったレシート
    ReceiptDocument Function(String receiptNumber, DateTime issuedAt)?
    localReceipt,
  }) async {
    final soldAt = DateTime.now();
    final Map<String, dynamic> requestBody = {
      'client_request_id': requestId ?? newRequestId(),
      'sale': {
        'total_amount': totalAmount,
        'subtotal_ex_tax': subtotalExTax,
        'tax_amount': taxAmount,
        'payment_method': payments.isNotEmpty ? payments.first['method'] : 0,
        'receipt_number': receiptNumber,
        // 販売時刻。オフライン後送でも実際の会計時刻がサーバーに記録される
        'sold_at': ReceiptDocuments.isoWithOffset(soldAt),
        // 客層キー（性別・年代）。未選択の場合は送信しない
        'customer_gender': ?customerGender,
        'customer_age_group': ?customerAgeGroup,
        // 小計割引・クーポン・まとめ買い割引
        ...saleOptions,
      },
      'customer_code': ?customerCode,
      'age_verified': ageVerified,
      'employee_id': employeeId,
      'details': details,
      'payments': payments,
      'tendered_amount': ?tenderedAmount,
      if (receiptNote != null && receiptNote.isNotEmpty)
        'receipt_note': receiptNote,
      // オフライン会計で先に使った番号を、サーバーが別の会計に払い出さないようにする
      'local_next_receipt_sequence': await _localNextSequence(),
    };

    // 練習モード: サーバーは確かめるだけで何も残さない。通信できなくても端末には保存しない
    final training = AppSession.instance.training;
    if (training) requestBody['training'] = true;

    Future<Map<String, dynamic>> saveOffline() => training
        ? Future.value({
            'success': true,
            'training': true,
            'receipt_number': '練習',
            'receipt': ?localReceipt?.call('練習', soldAt),
          })
        : _saveOffline(requestBody, soldAt, localReceipt);

    try {
      final response = await _post('/api/v1/sales', requestBody);

      if (_isRegistered(response)) {
        final responseData = jsonDecode(response.body) as Map<String, dynamic>;
        if (responseData['success'] == true) {
          if (training) return responseData;
          await _storeNextSequence(responseData['next_receipt_sequence']);
          // オンライン会計成功時にオフラインキューの送信も試みる（バックグラウンド）
          _tryDrainInBackground();
          return responseData;
        }
      }
      // サーバー側の一時的な障害（502 等）は通信断と同じ扱いにする。
      // 実は登録済みだった場合も、後送時に冪等キーで照合される
      if (const {502, 503, 504}.contains(response.statusCode)) {
        return await saveOffline();
      }
      throw SaleRejectedException.fromResponse(response);
    } on SocketException {
      return await saveOffline();
    } on TimeoutException {
      return await saveOffline();
    } on http.ClientException {
      return await saveOffline();
    }
  }

  static Future<int> _localNextSequence() async =>
      int.tryParse(await _storage.read(key: 'NextReceiptSequence') ?? '') ?? 1;

  // 次回オフライン採番の基準を保存する。未送信の会計で採番済みの番号より前には戻さない
  static Future<void> _storeNextSequence(Object? value) async {
    final next = int.tryParse(value?.toString() ?? '');
    if (next == null) return;
    if (next > await _localNextSequence()) {
      await _storage.write(key: 'NextReceiptSequence', value: next.toString());
    }
  }

  /// 領収書発行を記録する（発行履歴がジャーナルに残り、2回目以降は再発行になる）。
  Future<Map<String, dynamic>> issueReceipt({
    required int saleId,
    required int employeeId,
    String? addressee,
    String? purpose,
  }) async {
    final response = await _post('/api/v1/sales/$saleId/issue_receipt', {
      'employee_id': employeeId,
      if (addressee != null && addressee.isNotEmpty) 'addressee': addressee,
      if (purpose != null && purpose.isNotEmpty) 'purpose': purpose,
    });

    return jsonDecode(response.body) as Map<String, dynamic>;
  }

  /// オフラインキューの送信をバックグラウンドで試みる（エラーは無視）
  void _tryDrainInBackground() {
    drainOfflineQueue().catchError((_) => 0);
  }

  // ローカル採番したレシート番号を付与してオフラインキューに保存する
  Future<Map<String, dynamic>> _saveOffline(
    Map<String, dynamic> requestBody,
    DateTime soldAt,
    ReceiptDocument Function(String receiptNumber, DateTime issuedAt)?
    localReceipt,
  ) async {
    // 残高・利用回数をサーバーで確認する必要があるものは、通信できないときは受け付けない
    final usesPoints = (requestBody['payments'] as List<dynamic>).any(
      (p) => onlineOnlyMethods.contains((p as Map)['method']),
    );
    final sale = requestBody['sale'] as Map<String, dynamic>;
    if (usesPoints || sale['coupon_code'] != null) {
      throw const SaleRejectedException(
        '通信できないため、ポイント・掛売・クーポンは利用できません。通信の回復後にもう一度「会計確定」を押すか、別の支払い方法に変更してください。',
        code: 'offline',
      );
    }

    final receiptNumber = await _generateLocalReceiptNumber();
    (requestBody['sale'] as Map<String, dynamic>)['receipt_number'] =
        receiptNumber;

    // 端末で印字した内容を会計と一緒に送り、ジャーナルにそのまま残す
    final receipt = localReceipt?.call(receiptNumber, soldAt);
    if (receipt != null) requestBody['printed_receipt'] = receipt;

    await _offlineRepo.enqueue(receiptNumber, requestBody);

    return {
      'success': true,
      'offline': true,
      'receipt_number': receiptNumber,
      'receipt': ?receipt,
    };
  }

  // 「ログイン名-店舗名-POS番号-連番」形式でオフライン用レシート番号を生成する
  Future<String> _generateLocalReceiptNumber() async {
    final posId = await _storage.read(key: 'ReceiptPosId') ?? '0';
    final userLoginName =
        await _storage.read(key: 'ReceiptUserLoginName') ?? 'unknown';
    final storeAsciiName =
        await _storage.read(key: 'ReceiptStoreAsciiName') ?? 'unknown';
    final seq = await _localNextSequence();

    await _storage.write(
      key: 'NextReceiptSequence',
      value: (seq + 1).toString(),
    );

    return '$userLoginName-$storeAsciiName-$posId-${seq.toString().padLeft(8, '0')}';
  }

  /// 未送信のオフライン会計をサーバーに一括送信する。
  /// 返り値は送信成功した件数。ネットワークエラーが発生した時点で処理を中断する。
  ///
  /// - 送信済みかどうかはサーバーが冪等キー（client_request_id）で照合するため、
  ///   タイムアウトで結果が分からなかった会計を再送しても二重計上されない。
  /// - サーバーに拒否された会計（再送しても成功しない 4xx）は削除せず failed として残す。
  Future<int> drainOfflineQueue() async {
    // 同時に2つの送信処理が走らないようにする
    if (_draining) return 0;
    _draining = true;
    try {
      return await _drain();
    } finally {
      _draining = false;
    }
  }

  static bool _draining = false;

  Future<int> _drain() async {
    final pending = await _offlineRepo.getPending();
    if (pending.isEmpty) return 0;

    int sent = 0;
    for (final row in pending) {
      final id = row['id'] as int;
      final payload =
          jsonDecode(row['payload'] as String) as Map<String, dynamic>;

      // 旧バージョンで保存された会計には冪等キーがないため、送信前に付与して保存する
      if (payload['client_request_id'] == null) {
        payload['client_request_id'] = newRequestId();
        await _offlineRepo.updatePayload(id, payload);
      }

      try {
        final response = await PosApiClient.send(
          'POST',
          '/api/v1/sales',
          body: payload,
        );

        if (_isRegistered(response)) {
          final data = jsonDecode(response.body) as Map<String, dynamic>;
          if (data['success'] == true) {
            await _offlineRepo.delete(id);
            await _storeNextSequence(data['next_receipt_sequence']);
            sent++;
          }
        } else if (isPermanentFailure(response.statusCode)) {
          // 409（レシート番号重複）・422（入力不正）等は再送しても成功しないため、
          // 再送対象から外して failed として残す（売上データは削除しない）
          await _offlineRepo.markFailed(id, _errorSummary(response));
        }
        // 401/403（トークン・権限）、408/429、5xx はキューに残し次回再試行
      } on PosApiConfigException {
        // 未セットアップ（接続先・トークンなし）の場合は送信しようがないので中断
        break;
      } on SocketException {
        break;
      } on TimeoutException {
        break;
      } on http.ClientException {
        break;
      } catch (_) {
        // その他のエラーはキューに残したまま次へ進む
      }
    }
    return sent;
  }

  // 再送しても結果が変わらない 4xx か（認証・権限・タイムアウト・レート制限は除く）
  @visibleForTesting
  static bool isPermanentFailure(int status) =>
      status >= 400 &&
      status < 500 &&
      !const {401, 403, 408, 429}.contains(status);

  // failed として記録するエラー内容（サーバーのエラーメッセージ、なければステータスコード）
  static String _errorSummary(http.Response response) {
    final data = PosApiClient.parseJson(response);
    final errors = data['errors'];
    if (errors is List && errors.isNotEmpty) {
      return 'HTTP ${response.statusCode}: ${errors.join(', ')}';
    }
    return 'HTTP ${response.statusCode}: ${data['message'] ?? ''}';
  }
}

/// 会計がサーバーに受け付けられなかったことを表す例外。[code] で画面側の対応を分ける
class SaleRejectedException implements Exception {
  const SaleRejectedException(this.message, {this.code, this.status});

  factory SaleRejectedException.fromResponse(http.Response response) {
    final data = PosApiClient.parseJson(response);
    final errors = data['errors'];
    return SaleRejectedException(
      errors is List && errors.isNotEmpty
          ? errors.join('\n')
          : data['message']?.toString() ?? 'サーバーエラー: ${response.statusCode}',
      code: data['code'] as String?,
      status: response.statusCode,
    );
  }

  final String message;
  final String? code;
  final int? status;

  @override
  String toString() => message;
}
