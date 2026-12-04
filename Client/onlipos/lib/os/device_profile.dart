/// 端末の一括設定（管理画面の「端末の一括設定」）を受け取り、OnLiPosOS の
/// Wi-Fi（WPA2 / 802.1X）・有線の 802.1X・VPN（WireGuard）・客用表示に反映する。
/// 内容が変わったとき（version が変わったとき）だけ設定し直し、結果をサーバーに知らせる。
library;

import 'dart:convert';
import 'dart:developer' as developer;

import 'package:flutter/foundation.dart';
import 'package:onlipos/api/pos_api_client.dart';
import 'package:onlipos/customer_display/local_customer_display.dart';
import 'package:onlipos/os/network.dart';
import 'package:onlipos/os/onliposos.dart';
import 'package:onlipos/storage/secure_store.dart';

class DeviceProfileService {
  DeviceProfileService._();

  static const _versionKey = 'DeviceProfileVersion';
  static const _storage = SecureStore();
  static Future<void>? _running;

  /// テストで客用表示の切り替えを差し替える
  @visibleForTesting
  static Future<void> Function(bool enabled) setCustomerDisplay =
      LocalCustomerDisplay.setEnabled;

  /// 同期のあとに呼ぶ。OnLiPosOS 以外・インストーラーでは何もしない。同時には1回だけ動く
  static Future<void> refresh() {
    if (!OnLiPosOS.isRunning || OnLiPosOS.isInstaller) return Future.value();
    return _running ??= _refresh().whenComplete(() => _running = null);
  }

  static Future<void> _refresh() async {
    try {
      final response = await PosApiClient.send('GET', '/api/v1/device_profile');
      if (response.statusCode != 200) return;
      final body = jsonDecode(utf8.decode(response.bodyBytes));
      final profile = (body as Map<String, dynamic>)['profile'];
      final saved = await _storage.read(key: _versionKey);
      if (profile is! Map<String, dynamic>) {
        // 割り当てが外れたら、配った VPN だけ消す（Wi-Fi はつながらなくならないよう残す）
        if (saved != null) {
          await NetworkManagerClient.instance.setWireGuard(null);
          await _storage.delete(key: _versionKey);
        }
        return;
      }
      final version = '${profile['version']}';
      if (version == saved) return;

      final errors = await apply(profile);
      if (errors.isEmpty) {
        await _storage.write(key: _versionKey, value: version);
      }
      await PosApiClient.send(
        'POST',
        '/api/v1/device_profile/report',
        body: {
          'version': version,
          if (errors.isNotEmpty) 'error': errors.join(' / '),
        },
      );
    } catch (e) {
      developer.log('Device profile error: $e');
    }
  }

  /// 設定を反映する。うまくいかなかったものの説明を返す（すべてできたら空）
  @visibleForTesting
  static Future<List<String>> apply(Map<String, dynamic> profile) async {
    final nm = NetworkManagerClient.instance;
    final errors = <String>[];
    final eapJson = profile['eap'];
    final eap = eapJson is Map<String, dynamic>
        ? EapCredentials.fromJson(eapJson)
        : null;

    final wifi = profile['wifi'];
    if (wifi is Map<String, dynamic>) {
      try {
        final security = '${wifi['security']}';
        await nm.connectWifi(
          '${wifi['ssid']}',
          password: security == 'psk' ? '${wifi['password'] ?? ''}' : '',
          hidden: wifi['hidden'] == true,
          eap: security == 'eap' ? eap : null,
        );
      } catch (e) {
        errors.add('Wi-Fi: $e');
      }
    }

    try {
      final wired = profile['wired_8021x'] == true ? eap : null;
      for (final device in await nm.devices()) {
        if (device.type == NetworkDeviceType.ethernet) {
          await nm.setWired8021x(device, wired);
        }
      }
    } catch (e) {
      errors.add('有線 802.1X: $e');
    }

    try {
      final vpn = profile['vpn'];
      await nm.setWireGuard(vpn is Map ? '${vpn['config']}' : null);
    } catch (e) {
      errors.add('VPN: $e');
    }

    switch (profile['customer_display']) {
      case 'on':
        await setCustomerDisplay(true);
      case 'off':
        await setCustomerDisplay(false);
    }
    return errors;
  }
}
