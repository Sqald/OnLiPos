// アプリの版は pubspec.yaml と PosApiClient.appVersion（画面とサーバーに出す）でそろえる
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:onlipos/api/pos_api_client.dart';

void main() {
  test('pubspec.yaml の version と appVersion が同じ', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    final version = RegExp(
      r'^version:\s*([0-9.]+)',
      multiLine: true,
    ).firstMatch(pubspec)!.group(1);
    expect(PosApiClient.appVersion, version);
    // Microsoft Store 用の版（Private だけにある）も同じにする
    final msix = RegExp(
      r'^\s*msix_version:\s*([0-9.]+)',
      multiLine: true,
    ).firstMatch(pubspec)?.group(1);
    if (msix != null) expect(msix, '$version.0');
  });
}
