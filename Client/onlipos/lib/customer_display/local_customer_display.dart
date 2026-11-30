/// 同じ PC につないだ2つ目の画面に客用表示を出す（Windows / macOS / Linux / OnLiPosOS）。
///
/// 客用表示は同じアプリを別のプロセスとして起動し、`ONLIPOS_CUSTOMER_DISPLAY=<port>:<token>` を渡す。
/// レジ側は 127.0.0.1 の空いているポートで待ち、表示内容を1行1件の JSON で送る。
/// レジ側が終わると接続が切れ、客用表示も終わる。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onlipos/customer_display/customer_display_screen.dart';
import 'package:onlipos/os/onliposos.dart';
import 'package:onlipos/storage/secure_store.dart';
import 'package:onlipos/ui/app_theme.dart';
import 'package:screen_retriever/screen_retriever.dart';
import 'package:window_manager/window_manager.dart';

class LocalCustomerDisplay {
  static const envName = 'ONLIPOS_CUSTOMER_DISPLAY';
  static const storageKey = 'LocalCustomerDisplayEnabled';
  static const windowTitle = 'OnLiPos 客用表示';
  static const _storage = SecureStore();

  static bool get supported =>
      !kIsWeb && (Platform.isLinux || Platform.isWindows || Platform.isMacOS);

  /// この起動が客用表示用か（main で使う）
  static String? get childArgument =>
      kIsWeb ? null : Platform.environment[envName];

  static ServerSocket? _server;
  static Socket? _client;
  static Process? _process;
  static String _token = '';
  static DateTime? _lastLaunch;
  static CustomerDisplayState _state = const CustomerDisplayState();

  /// 設定していなければ、OnLiPosOS では使う（画面が2つあるときだけ表示される）
  static Future<bool> isEnabled() async {
    if (!supported) return false;
    final stored = await _storage.read(key: storageKey);
    return stored == null ? OnLiPosOS.isRunning : stored == 'true';
  }

  static Future<void> setEnabled(bool value) async {
    await _storage.write(key: storageKey, value: value.toString());
    value ? await start() : await stop();
  }

  /// つながっている画面の数
  static Future<int> displayCount() async {
    if (!supported) return 1;
    try {
      return (await screenRetriever.getAllDisplays()).length;
    } catch (_) {
      return 1;
    }
  }

  static Future<void> startIfEnabled() async {
    try {
      if (await isEnabled()) await start();
    } catch (e) {
      debugPrint('客用表示を起動できません: $e');
    }
  }

  /// 2つ目の画面があれば客用表示を起動する
  static Future<void> start() async {
    if (!supported || _process != null) return;
    if (await displayCount() < 2) return;
    _lastLaunch = DateTime.now();
    _state = CustomerDisplayState(
      storeName: await _storage.read(key: 'StoreName') ?? '',
    );
    _server ??= await _listen();
    _process = await Process.start(
      Platform.resolvedExecutable,
      const [],
      environment: {envName: '${_server!.port}:$_token'},
    );
    unawaited(
      _process!.exitCode.then((_) {
        _process = null;
        _client = null;
      }),
    );
  }

  static Future<void> stop() async {
    _process?.kill();
    _process = null;
    await _client?.close();
    _client = null;
  }

  static Future<ServerSocket> _listen() async {
    final random = Random.secure();
    _token = List.generate(
      16,
      (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((socket) {
      // 最初の1行が合言葉と一致した接続だけに送る
      utf8.decoder
          .bind(socket)
          .transform(const LineSplitter())
          .first
          .then((line) {
            if (line != _token) return socket.destroy();
            _client?.destroy();
            _client = socket;
            _send();
          })
          .catchError((_) => socket.destroy());
    });
    return server;
  }

  static void show(CustomerDisplayState state) {
    _state = CustomerDisplayState(
      storeName: _state.storeName,
      items: state.items,
      total: state.total,
      paid: state.paid,
      change: state.change,
    );
    if (_client != null) {
      _send();
    } else if (_process == null &&
        _lastLaunch != null &&
        DateTime.now().difference(_lastLaunch!) > const Duration(seconds: 30)) {
      // 客用表示が閉じられていたら、間をあけて起動し直す
      unawaited(startIfEnabled());
    }
  }

  static void _send() {
    try {
      _client?.writeln(jsonEncode(_state.toJson()));
    } catch (_) {
      _client = null;
    }
  }
}

/// 客用表示として起動したときのアプリ
class CustomerDisplayApp extends StatefulWidget {
  final String argument;

  const CustomerDisplayApp({super.key, required this.argument});

  @override
  State<CustomerDisplayApp> createState() => _CustomerDisplayAppState();
}

class _CustomerDisplayAppState extends State<CustomerDisplayApp> {
  CustomerDisplayState _state = const CustomerDisplayState();

  @override
  void initState() {
    super.initState();
    _placeWindow();
    _connect();
  }

  // レジの画面ではない方の画面に、全画面で出す（キーボード・バーコードの入力はレジ側に残す）
  Future<void> _placeWindow() async {
    // OnLiPosOS では画面管理（sway）が、窓の名前を見て2つ目の画面に全画面で出す
    if (OnLiPosOS.isRunning) return;
    await windowManager.ensureInitialized();
    final primary = await screenRetriever.getPrimaryDisplay();
    final displays = await screenRetriever.getAllDisplays();
    final target = displays.firstWhere(
      (d) => d.id != primary.id,
      orElse: () => displays.last,
    );
    await windowManager.waitUntilReadyToShow(
      WindowOptions(title: LocalCustomerDisplay.windowTitle, size: target.size),
      () async {
        await windowManager.setPosition(target.visiblePosition ?? Offset.zero);
        await windowManager.show(inactive: true);
        await Future.delayed(const Duration(milliseconds: 300));
        await windowManager.setFullScreen(true);
      },
    );
  }

  Future<void> _connect() async {
    final parts = widget.argument.split(':');
    try {
      final socket = await Socket.connect(
        InternetAddress.loopbackIPv4,
        int.parse(parts[0]),
      );
      socket.writeln(parts.length > 1 ? parts[1] : '');
      await for (final line
          in utf8.decoder.bind(socket).transform(const LineSplitter())) {
        final decoded = jsonDecode(line);
        if (decoded is Map<String, dynamic> && mounted) {
          setState(() => _state = CustomerDisplayState.fromJson(decoded));
        }
      }
    } catch (e) {
      debugPrint('客用表示: $e');
    }
    // レジ側が終わったら一緒に終わる
    exit(0);
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: LocalCustomerDisplay.windowTitle,
    theme: buildAppTheme(),
    debugShowCheckedModeBanner: false,
    home: CustomerDisplayScreen(state: _state),
  );
}
