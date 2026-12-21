/// アプリのエントリポイント。
/// 起動直後は空の`runApp`でUIを先に表示し、その後バックグラウンドで
/// ログイントークンの有無を確認して初回セットアップ画面かログイン画面かを振り分ける。
/// デスクトップ環境ではウィンドウの全画面化、モバイル環境では横画面固定も行う。
library;

import 'package:material_ui/material_ui.dart';
import 'package:onlipos/startup/desktop_window.dart';
import 'package:onlipos/customer_display/local_customer_display.dart';
import 'package:onlipos/os/installer_view.dart';
import 'package:onlipos/os/onliposos.dart';
import 'package:onlipos/os/update/os_updater.dart';
import 'package:onlipos/os/ztp/provision_view.dart';
import 'package:onlipos/os/ztp/provisioner.dart';
import 'package:onlipos/login/login_top_view.dart';
import 'package:onlipos/setup/setup_view.dart';
import 'package:onlipos/ui/app_theme.dart';
import 'package:onlipos/ui/common.dart';
import 'package:onlipos/ui/ime_control.dart';
import 'package:onlipos/ui/status_footer.dart';

import 'dart:async';
import 'dart:io';

import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:onlipos/storage/secure_store.dart';
import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();

  PlatformDispatcher.instance.onError = (error, stack) {
    if (error is AssertionError &&
        error.message.toString().contains('data.physical != 0')) {
      return true;
    }
    return false;
  };

  if (!kIsWeb && (Platform.isLinux || Platform.isWindows || Platform.isMacOS)) {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
  }

  // 2つ目の画面の客用表示として起動されたとき
  final customerDisplay = LocalCustomerDisplay.childArgument;
  if (customerDisplay != null) {
    runApp(CustomerDisplayApp(argument: customerDisplay));
    return;
  }

  ImeControl.attach();

  // 修正ポイント1: main()で待機せず、速攻でrunAppを呼んでWindowsに正常なアプリだと認識させる
  runApp(const MyApp());
}

/// アプリのルートウィジェット。初期表示先(セットアップ/ログイン)が決まるまでは
/// ローディング表示を出し、非同期で初期化を行う。
class MyApp extends StatefulWidget {
  const MyApp({super.key});

  @override
  State<MyApp> createState() => _MyAppState();
}

class _MyAppState extends State<MyApp> {
  Widget? initialView;

  // Widget構築後に非同期初期化処理を開始する
  @override
  void initState() {
    super.initState();
    _initializeApp();
  }

  // 修正ポイント2: アプリのUIが起動した"後"に裏で設定を読み込む
  Future<void> _initializeApp() async {
    // OnLiPosOS の USB 起動の「Install OnLiPosOS」では、インストール画面だけを出す
    // ゼロタッチ設定ファイル（インストール）があれば、ディスクの確認だけの画面にする
    if (OnLiPosOS.isInstaller) {
      final found = await ProvisionSource.find();
      final file = found?.file;
      setState(
        () => initialView = InstallerPage(
          provision: file?.osMode == 'install' ? file : null,
        ),
      );
      return;
    }

    // 1. ストレージの読み込み
    const storage = SecureStore();
    String? loginToken;
    String? storageError;
    ProvisionFound? provision;
    try {
      loginToken = await storage.read(key: 'LoginToken');
    } catch (e) {
      // OnLiPosOS で鍵が読めないときなど。初期設定へ進むと登録が二重になるため止める
      storageError = e.toString();
    }
    // まだ登録していない OnLiPosOS の端末: ゼロタッチ設定ファイルがあれば自動で登録する
    if (storageError == null && loginToken == null) {
      provision = await ProvisionSource.find();
    }

    if (mounted) {
      setState(() {
        if (storageError != null) {
          initialView = Scaffold(
            body: EmptyState(
              icon: Icons.lock_outline,
              title: '端末の情報を読めません',
              message: storageError,
            ),
          );
        } else if (loginToken == null && provision != null) {
          initialView = ProvisionPage(found: provision);
        } else if (loginToken == null) {
          initialView = const SetupPage(title: '初期設定');
        } else {
          initialView = const LoginTopView();
        }
      });
    }

    // 2. デスクトップ向けのウィンドウ設定
    // OnLiPosOS では画面管理（sway）が窓を全画面にして画面に割り当てる。
    // アプリから大きさを変えると画面の左上に小さく寄ってしまうので、何もしない
    if (OnLiPosOS.isRunning) {
      if (!OnLiPosOS.isInstaller) {
        // OS の更新を取り込んだあとの最初の起動なら、立ち上がれたことを伝える（伝えないと更新は取り消される）
        if (OnLiPosOS.canUpdateOs) unawaited(OsUpdater.confirmWhenStarted());
        await LocalCustomerDisplay.startIfEnabled();
      }
    } else if (!kIsWeb &&
        (Platform.isWindows || Platform.isMacOS || Platform.isLinux)) {
      // 最初の描画のあと（窓ができてから）に、大きさを決めて全画面にする
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        await DesktopWindow.showMain();
        // 2つ目の画面があれば客用表示を出す
        await LocalCustomerDisplay.startIfEnabled();
      });
    }

    // 3. モバイル向けの全画面＆横画面固定設定
    if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
      await SystemChrome.setPreferredOrientations([
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
    }
  }

  // 初期画面が確定するまではローディング表示、確定後は該当画面をhomeに設定する
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'OnLiPos',
      theme: buildAppTheme(),
      navigatorKey: appNavigatorKey,
      // 日付の選択画面などを日本語で表示する
      locale: const Locale('ja'),
      supportedLocales: const [Locale('ja')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      builder: withStatusFooter,
      // initialViewが決まるまではローディングインジケーターを出しておく
      home:
          initialView ??
          const Scaffold(body: Center(child: CircularProgressIndicator())),
    );
  }
}
