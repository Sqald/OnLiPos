// 精算前のレジがあるときに、開設せずに営業を再開できることを確認する
import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:onlipos/login/login_top_view.dart';
import 'package:onlipos/menu/menu_top_view.dart';
import 'package:onlipos/startup/open_view.dart';
import 'package:onlipos/ui/app_session.dart';
import 'package:onlipos/ui/app_theme.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'support/input.dart';

const _session = {'id': 1, 'z_number': 1, 'business_date': '2026-11-23'};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  Map<String, dynamic> loginExtra = {};
  var openResponse = http.Response('{}', 404);
  final paths = <String>[];

  setUpAll(() {
    final dir = Directory.systemTemp.createTempSync('onlipos_resume');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => dir.path,
        );
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  http.Response json(Object body, int status) => http.Response.bytes(
    utf8.encode(jsonEncode(body)),
    status,
    headers: {'content-type': 'application/json; charset=utf-8'},
  );

  Future<void> run(
    WidgetTester tester,
    Widget page,
    Future<void> Function(Future<void> Function() settle) body,
  ) => http.runWithClient(
    () async {
      paths.clear();
      FlutterSecureStorage.setMockInitialValues({
        'AccessUrl': 'https://pos.example.com',
        'LoginToken': 'token',
      });
      tester.view.physicalSize = const Size(1280, 720);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      addTearDown(AppSession.instance.endBusiness);
      await tester.pumpWidget(MaterialApp(theme: buildAppTheme(), home: page));
      await body(() async {
        for (var i = 0; i < 8; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 10)),
          );
          await tester.pump(const Duration(milliseconds: 150));
        }
      });
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 7));
    },
    () => MockClient((request) async {
      paths.add(request.url.path);
      if (request.url.path.endsWith('top_user_login')) {
        return json({
          'success': true,
          'employee_id': 1,
          'employee_name': '山田',
          'permissions': ['open_register'],
          ...loginExtra,
        }, 200);
      }
      if (request.url.path.endsWith('pos_devices/open')) return openResponse;
      return http.Response('{}', 404);
    }),
  );

  Future<void> login(
    WidgetTester tester,
    Future<void> Function() settle,
  ) async {
    await typeInto(tester, keyField('従業員番号'), '1001');
    await typeInto(tester, keyField('PIN（暗証番号）'), '1234');
    await tester.tap(find.text('業務を始める'));
    await settle();
  }

  testWidgets('精算前のレジがあれば、開設せずにメニューへ進む', (tester) async {
    loginExtra = {'register_session': _session};
    await run(tester, const LoginTopView(), (settle) async {
      await login(tester, settle);
      expect(find.text('レジは開設済みです'), findsOneWidget);
      await tester.tap(find.text('営業を続ける'));
      await settle();
      expect(find.byType(MenuTopView), findsOneWidget);
      // 選んだ日付ではなく、開設したときの営業日で続ける
      expect(AppSession.instance.businessDate, DateTime(2026, 11, 23));
      expect(paths.where((p) => p.endsWith('/open')), isEmpty);
    });
  });

  testWidgets('再開をやめると、ログイン画面に残る', (tester) async {
    loginExtra = {'register_session': _session};
    await run(tester, const LoginTopView(), (settle) async {
      await login(tester, settle);
      await tester.tap(find.text('やめる'));
      await settle();
      expect(find.byType(LoginTopView), findsOneWidget);
      expect(AppSession.instance.businessDate, isNull);
    });
  });

  testWidgets('精算済みなら、これまでどおりレジ開設へ進む', (tester) async {
    for (final extra in [
      {'register_session': null},
      <String, dynamic>{}, // この項目を返さない以前のサーバー
    ]) {
      loginExtra = extra;
      await run(tester, const LoginTopView(), (settle) async {
        await login(tester, settle);
        expect(find.byType(OpenView), findsOneWidget);
      });
    }
  });

  testWidgets('開設が済んでいたと分かったときも、営業を続けられる', (tester) async {
    openResponse = json({
      'success': false,
      'code': 'register_already_open',
      'message': '前回のレジ精算が完了していません',
      'register_session': _session,
    }, 422);
    await run(
      tester,
      OpenView(
        employeeId: 1,
        employeeName: '山田',
        openDate: DateTime(2026, 11, 24),
      ),
      (settle) async {
        await tester.tap(find.text('レジを開設する'));
        await settle();
        await tester.tap(find.text('0円で開設する'));
        await settle();
        expect(find.text('レジは開設済みです'), findsOneWidget);
        await tester.tap(find.text('営業を続ける'));
        await settle();
        expect(find.byType(MenuTopView), findsOneWidget);
      },
    );
  });
}
