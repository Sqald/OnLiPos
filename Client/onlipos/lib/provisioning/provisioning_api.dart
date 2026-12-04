/// 端末プロビジョニングAPIクライアント。ハードウェア設定・店舗情報など
/// サーバー側で管理する端末設定を取得する。
library;

import 'dart:convert';

import 'package:onlipos/api/pos_api_client.dart';
import 'package:onlipos/storage/secure_store.dart';

class ProvisioningApi {
  /// サーバーから端末のプロビジョニングデータ(ハードウェア設定・店舗情報)を取得する
  static Future<Map<String, dynamic>> getProvisioning() async {
    try {
      final response = await PosApiClient.send(
        'POST',
        '/api/v1/pos_devices/provisioning',
        body: const <String, dynamic>{},
      );

      if (response.statusCode == 200) {
        final data = jsonDecode(response.body);
        if (data['success'] == true) {
          return data['provisioning'];
        } else {
          throw Exception(data['message'] ?? 'プロビジョニングデータの取得に失敗しました');
        }
      } else {
        throw Exception('サーバーエラー: ${response.statusCode}');
      }
    } catch (e) {
      if (e is Exception) {
        rethrow;
      }
      throw Exception('通信エラーが発生しました: $e');
    }
  }

  /// 端末の設定（プリンター・端末の役割・店舗名・お店の種類）を端末に保存する。
  /// 保存した項目を、画面に出す名前と値で返す
  static Future<Map<String, String>> apply(
    Map<String, dynamic> provisioningData,
  ) async {
    const storage = SecureStore();
    final applied = <String, String>{};
    final hw = provisioningData['hardware_settings'];
    if (hw is Map) {
      if (hw['receipt_printer_ip'] != null) {
        final val = hw['receipt_printer_ip'].toString();
        await storage.write(key: 'PrinterIP', value: val);
        applied['プリンター'] = val;
      }
      if (hw['drawer_kick_command'] != null) {
        await storage.write(
          key: 'DrawerKickCommand',
          value: hw['drawer_kick_command'].toString(),
        );
      }
      if (hw['pos_role'] != null) {
        final val = hw['pos_role'].toString();
        await storage.write(key: 'PosRole', value: val);
        applied['端末の役割'] = val == 'host'
            ? 'ホスト機'
            : val == 'client'
            ? 'クライアント機'
            : '標準';
      }
    }
    final storeCtx = provisioningData['store_context'];
    if (storeCtx is Map) {
      if (storeCtx['store_name'] != null) {
        final val = storeCtx['store_name'].toString();
        await storage.write(key: 'StoreName', value: val);
        applied['店舗'] = val;
      }
      for (final (from, to) in const [
        ('tax_rate_standard', 'TaxRateStandard'),
        ('tax_rate_reduced', 'TaxRateReduced'),
      ]) {
        if (storeCtx[from] != null) {
          await storage.write(key: to, value: storeCtx[from].toString());
        }
      }
      if (storeCtx['store_mode'] != null) {
        final val = storeCtx['store_mode'].toString();
        await storage.write(key: 'StoreMode', value: val);
        applied['お店の種類'] = val == 'restaurant'
            ? '飲食店'
            : val == 'retail'
            ? '小売店'
            : '標準';
      }
    }
    return applied;
  }

  /// 管理画面で変えた端末の設定を取り直す（メニューを開いたとき。通信できなくても何もしない）
  static Future<void> refresh() async {
    try {
      await apply(await getProvisioning());
    } catch (_) {
      // 設定がない・通信できないときは、いまの設定のまま
    }
  }
}
