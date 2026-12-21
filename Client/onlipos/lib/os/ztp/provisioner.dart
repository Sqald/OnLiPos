/// ゼロタッチ設定ファイルを探し、ネットワークの設定とサーバーへの登録を行う。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:onlipos/os/network.dart';
import 'package:onlipos/os/onliposos.dart';
import 'package:onlipos/os/ztp/provision_file.dart';
import 'package:onlipos/setup/setup_api.dart';

/// 見つけた設定ファイル（読めなかったときは [error]）
class ProvisionFound {
  const ProvisionFound({required this.path, this.file, this.error});

  final String path;
  final ProvisionFile? file;
  final String? error;

  /// インストーラーが入れたもの（登録できたら消す）
  bool get installed => path == ProvisionSource.installedPath;
}

class ProvisionSource {
  /// USB メモリ・SD カードのファイルを OS（onliposos-provision）が写した場所
  static const bootPath = '/run/onliposos/provision.json';

  /// インストーラーが入れた場所（Client のデータの場所）
  static String get installedPath {
    final dir =
        Platform.environment['ONLIPOSOS_DATA_DIR'] ??
        '/var/lib/onliposos/client';
    return '$dir/provision.json';
  }

  /// テストで差し替える
  @visibleForTesting
  static List<String>? pathsOverride;

  /// 探す場所（先にあるものを使う）
  static List<String> get paths => pathsOverride ?? [installedPath, bootPath];

  /// 設定ファイルを探す。OnLiPosOS のインストール済み・USB に保存ありの起動・インストーラーだけ
  /// （保存なしのお試し起動では、登録コードを使っても再起動で消えるので使わない）
  static Future<ProvisionFound?> find() async {
    if (pathsOverride == null &&
        !(OnLiPosOS.isRunning &&
            const {
              'installed',
              'persistent',
              'install',
            }.contains(OnLiPosOS.mode))) {
      return null;
    }
    for (final path in paths) {
      final file = File(path);
      try {
        if (!await file.exists()) continue;
        final text = await file.readAsString();
        return ProvisionFound(path: path, file: ProvisionFile.parse(text));
      } on ProvisionFormatException catch (e) {
        return ProvisionFound(path: path, error: e.message);
      } on FileSystemException catch (e) {
        return ProvisionFound(path: path, error: '設定ファイルを読めません（${e.message}）');
      }
    }
    return null;
  }

  /// 登録できたあと: インストーラーが入れたものは消す（USB メモリ・SD カードのものはそのまま残す）
  static Future<void> consumed(ProvisionFound found) async {
    if (!found.installed) return;
    try {
      await File(found.path).delete();
    } on FileSystemException {
      // 消せなくても、登録済みなので次からは使わない
    }
  }
}

enum ProvisionStep { network, server, enroll }

/// ネットワークの設定 → サーバーにつながるのを待つ → 登録コードで登録
class Provisioner {
  Provisioner({
    NetworkManagerClient? network,
    SetupApi? api,
    this.serverWait = const Duration(seconds: 90),
    this.retryInterval = const Duration(seconds: 3),
  }) : _nm = network,
       _api = api ?? SetupApi();

  final NetworkManagerClient? _nm;
  final SetupApi _api;
  final Duration serverWait;
  final Duration retryInterval;

  NetworkManagerClient get network => _nm ?? NetworkManagerClient.instance;

  /// 登録できたら null、できなければ理由を返す。[onStep] で進み具合、[warnings] にネットワークの設定の失敗を入れる
  Future<String?> run(
    ProvisionFile file,
    ProvisionTerminal terminal, {
    void Function(ProvisionStep step)? onStep,
    List<String>? warnings,
  }) async {
    // 試験（QEMU）で、Client が設定ファイルを読んだことを記録から確かめる
    stdout.writeln('OnLiPos ゼロタッチ: 端末の登録を始めます（${terminal.id}）');
    onStep?.call(ProvisionStep.network);
    final problems = await applyNetwork(file.network, terminal);
    warnings?.addAll(problems);

    onStep?.call(ProvisionStep.server);
    final reachable = await waitForServer(file.server);
    if (!reachable) {
      return [
        'サーバー（${file.server}）につながりません。ネットワークの設定を確かめてください。',
        ...problems,
      ].join('\n');
    }

    onStep?.call(ProvisionStep.enroll);
    try {
      return await _api.enroll(url: file.server, code: terminal.code);
    } on TimeoutException {
      return 'サーバーから応答がありません。';
    } catch (e) {
      return '登録できませんでした（${e.toString().replaceFirst('Exception: ', '')}）';
    }
  }

  /// Wi-Fi・802.1X・固定 IP を設定する。うまくいかなかったものの説明を返す
  Future<List<String>> applyNetwork(
    ProvisionNetwork config,
    ProvisionTerminal terminal,
  ) async {
    if (!OnLiPosOS.isRunning && _nm == null) return const [];
    final nm = network;
    final problems = <String>[];
    final eapJson = config.eap;
    final eap = eapJson == null ? null : EapCredentials.fromJson(eapJson);

    final wifi = config.wifi;
    if (wifi != null) {
      final security =
          '${wifi['security'] ?? (wifi['password'] == null ? 'open' : 'psk')}';
      try {
        await nm.connectWifi(
          '${wifi['ssid']}',
          password: security == 'psk' ? '${wifi['password'] ?? ''}' : '',
          hidden: wifi['hidden'] == true,
          eap: security == 'eap' ? eap : null,
        );
      } catch (e) {
        problems.add('Wi-Fi（${wifi['ssid']}）につなげません: $e');
      }
    }

    if (config.wired8021x && eap != null) {
      try {
        for (final device in await nm.devices()) {
          if (device.type == NetworkDeviceType.ethernet) {
            await nm.setWired8021x(device, eap);
          }
        }
      } catch (e) {
        problems.add('有線 LAN の 802.1X を設定できません: $e');
      }
    }

    final ipv4 = config.ipv4;
    if (ipv4.manual) {
      try {
        if (!isIpv4(terminal.address)) {
          throw NetworkException('固定 IP のアドレス（${terminal.address}）が正しくありません。');
        }
        final type = ipv4.wifi
            ? NetworkDeviceType.wifi
            : NetworkDeviceType.ethernet;
        final candidates = [
          for (final d in await nm.devices())
            if (d.type == type) d,
        ];
        if (candidates.isEmpty) {
          throw NetworkException(
            ipv4.wifi ? 'Wi-Fi の装置がありません。' : '有線 LAN の差し込み口がありません。',
          );
        }
        // 有線が2つ以上あるときは、ケーブルがつながっている方
        final device = candidates.firstWhere(
          (d) => d.state != 'unavailable',
          orElse: () => candidates.first,
        );
        await nm.setIp(
          device,
          IpConfig(
            dhcp: false,
            address: terminal.address,
            prefix: ipv4.prefix,
            gateway: ipv4.gateway,
            dns: ipv4.dns,
          ),
        );
      } catch (e) {
        problems.add('固定 IP を設定できません: $e');
      }
    }
    return problems;
  }

  /// サーバーが何か応答するまで待つ（DHCP などでつながるまで少しかかる）
  Future<bool> waitForServer(String server) async {
    final deadline = DateTime.now().add(serverWait);
    final uri = Uri.parse(
      '${server.endsWith('/') ? server.substring(0, server.length - 1) : server}/up',
    );
    while (true) {
      try {
        await http.get(uri).timeout(const Duration(seconds: 10));
        return true;
      } catch (_) {
        if (DateTime.now().add(retryInterval).isAfter(deadline)) return false;
        await Future<void>.delayed(retryInterval);
      }
    }
  }
}
