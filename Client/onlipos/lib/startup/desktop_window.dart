// デスクトップ（Windows / macOS / Linux）の、このアプリの窓を操作する。
// window_manager 0.6 以降の API（nativeapi の Window）を使う。
import 'package:flutter/widgets.dart';
import 'package:window_manager/window_manager.dart';

class DesktopWindow {
  DesktopWindow._();

  /// このアプリの窓を返す。起動直後は窓がまだ見えていない（Windows では作業中の窓として
  /// 数えられない）ことがあるので、少し待ちながら何回か探す。見つからなければ null。
  static Future<Window?> current({
    int attempts = 30,
    Duration interval = const Duration(milliseconds: 100),
  }) async {
    for (var i = 0; i < attempts; i++) {
      final window = WindowManager.instance.getCurrent() ?? _onlyWindow();
      if (window != null) return window;
      await Future<void>.delayed(interval);
    }
    return null;
  }

  // この処理の窓が1つだけなら、それがこのアプリの窓
  static Window? _onlyWindow() {
    final all = WindowManager.instance.getAll();
    return all.length == 1 ? all.first : null;
  }

  /// レジの窓: 大きさとタイトルを決めて前に出し、少し置いてから全画面にする
  static Future<void> showMain() async {
    final window = await current();
    if (window == null) {
      debugPrint('DesktopWindow: 窓が見つかりません');
      return;
    }
    window.title = 'OnLiPos';
    window.isVisibleInTaskbar = true;
    window.setSize(const Size(1280, 720).toNative(), false);
    window.center();
    window.show();
    window.focus();
    // 一呼吸（300ミリ秒）置いてから全画面にする（すぐに切り替えると描画が残ることがある）
    await Future<void>.delayed(const Duration(milliseconds: 300));
    window.isFullScreen = true;
  }

  /// 客用表示の窓: 指定した画面の位置に、作業中の窓を奪わずに出して全画面にする
  static Future<void> showOn({
    required String title,
    required Offset position,
    required Size size,
  }) async {
    final window = await current();
    if (window == null) {
      debugPrint('DesktopWindow: 窓が見つかりません');
      return;
    }
    window.title = title;
    window.setSize(size.toNative(), false);
    window.position = position.toNative();
    window.showInactive();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    window.isFullScreen = true;
  }
}
