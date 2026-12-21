/// 初回セットアップ用のAPIクライアント。企業ID・店舗ID・端末ID・POSパスワードで
/// POS端末をサーバーに認証させ、発行されたトークンや店舗情報をSecureStorageへ保存する。
library;

import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:onlipos/storage/secure_store.dart';
import 'package:onlipos/api/pos_api_client.dart';

class SetupApi {
  /// POS端末をサーバーへログインさせ、成功時は認証トークン・店舗情報を保存して null を返す。
  /// 受け付けられなかったときは、その理由を返す
  Future<String?> posLogin({
    required String url,
    required String userLogin,
    required String storeName,
    required String posName,
    required String posPassword,
  }) async {
    final baseUrl = PosApiClient.normalizeBaseUrl(url.trim());
    final response = await http
        .post(
          Uri.parse('$baseUrl/api/v1/pos_devices/login'),
          headers: {
            'Content-Type': 'application/json',
            'Accept': 'application/json',
          },
          body: jsonEncode({
            "pos": {
              "userName": userLogin,
              "storeName": storeName,
              "posName": posName,
              "password": posPassword,
            },
          }),
        )
        .timeout(PosApiClient.defaultTimeout);

    return _saveLogin(response, baseUrl);
  }

  /// ゼロタッチ設定ファイルの使い捨ての登録コードで端末を登録する。返し方は [posLogin] と同じ
  Future<String?> enroll({required String url, required String code}) async {
    final baseUrl = PosApiClient.normalizeBaseUrl(url.trim());
    final response = await http
        .post(
          Uri.parse('$baseUrl/api/v1/pos_devices/enroll'),
          headers: {
            'Content-Type': 'application/json',
            'Accept': 'application/json',
          },
          body: jsonEncode({'code': code}),
        )
        .timeout(PosApiClient.defaultTimeout);
    return _saveLogin(response, baseUrl);
  }

  /// 登録の応答を読み、成功なら認証トークン・店舗情報を保存して null を返す
  Future<String?> _saveLogin(http.Response response, String baseUrl) async {
    final Map<String, dynamic> body;
    try {
      body = jsonDecode(response.body) as Map<String, dynamic>;
    } catch (_) {
      throw Exception('Failed to login: ${response.statusCode}');
    }

    if (body['success'] == true) {
      const storage = SecureStore();
      await storage.write(key: 'LoginToken', value: body['token']);
      await storage.write(key: 'AccessUrl', value: baseUrl);
      if (body['pos_id'] != null) {
        await storage.write(
          key: 'ReceiptPosId',
          value: body['pos_id'].toString(),
        );
      }
      if (body['user_login_name'] != null) {
        await storage.write(
          key: 'ReceiptUserLoginName',
          value: body['user_login_name'].toString(),
        );
      }
      if (body['store_ascii_name'] != null) {
        await storage.write(
          key: 'ReceiptStoreAsciiName',
          value: body['store_ascii_name'].toString(),
        );
      }
      if (body['next_receipt_sequence'] != null) {
        await storage.write(
          key: 'NextReceiptSequence',
          value: body['next_receipt_sequence'].toString(),
        );
      }
      // インボイス対応: 適格請求書発行事業者の登録番号と税端数処理方式
      await storage.write(
        key: 'InvoiceRegistrationNumber',
        value: body['invoice_registration_number']?.toString() ?? '',
      );
      await storage.write(
        key: 'TaxRoundingMethod',
        value: body['tax_rounding_method']?.toString() ?? 'round_down',
      );
      return null;
    }
    final message = body['message']?.toString() ?? '';
    return message.isEmpty ? '端末を登録できませんでした' : message;
  }
}
