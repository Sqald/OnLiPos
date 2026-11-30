// OnLiPosOS のカメラ読み取り（カメラの一覧・読み取り画面）
import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:onlipos/refund/qr_scan_receipt_view.dart';
import 'package:onlipos/scan/linux_camera.dart';
import 'package:onlipos/ui/app_theme.dart';

import 'support/qr_frame.dart';

class _FakeSource implements CameraFrameSource {
  final controller = StreamController<Uint8List>.broadcast();
  final exit = Completer<int>();
  bool closed = false;

  @override
  int get width => 640;
  @override
  int get height => 480;
  @override
  Stream<Uint8List> get frames => controller.stream;
  @override
  Future<int> get exitCode => exit.future;
  @override
  String get errorOutput => 'Device or resource busy';
  @override
  Future<void> close() async {
    closed = true;
    if (!exit.isCompleted) exit.complete(0);
  }
}

/// 映像を待つ間はくるくるが回り続けるので、決まった時間だけ進める
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  const front = LinuxCamera(device: '/dev/video0', name: 'Integrated Camera');
  const usb = LinuxCamera(device: '/dev/video2', name: 'USB2.0 HD UVC WebCam');
  late Map<String, _FakeSource> opened;

  setUp(() {
    FlutterSecureStorage.setMockInitialValues({});
    opened = {};
    CameraScan.availableOverride = true;
    CameraScan.camerasOverride = () => [front, usb];
    CameraScan.openOverride = (camera) async =>
        opened[camera.device] = _FakeSource();
  });

  tearDown(() {
    CameraScan.availableOverride = null;
    CameraScan.camerasOverride = null;
    CameraScan.openOverride = null;
  });

  Future<Future<String?>> openScanner(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late Future<String?> result;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => result = Navigator.of(context).push<String>(
              MaterialPageRoute(builder: (_) => const QrScanReceiptView()),
            ),
            child: const Text('開く'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('開く'));
    await settle(tester);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
    return result;
  }

  testWidgets('カメラの映像に写った QR を読んで、レシート番号を返す', (tester) async {
    final result = await openScanner(tester);
    expect(find.text('Integrated Camera'), findsOneWidget);
    final source = opened['/dev/video0']!;
    await tester.runAsync(() async {
      source.controller.add(frameWithQr('sqald-shibuya-1-00001234'));
      await Future<void>.delayed(const Duration(seconds: 2));
    });
    await settle(tester);
    expect(await result, 'sqald-shibuya-1-00001234');
    // 読み終わったらカメラを閉じる
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    expect(source.closed, isTrue);
  });

  testWidgets('プルダウンでカメラを変えると、そのカメラを開いて覚える', (tester) async {
    await openScanner(tester);
    await tester.tap(find.text('Integrated Camera'));
    await settle(tester);
    await tester.tap(find.text('USB2.0 HD UVC WebCam').last);
    await settle(tester);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
    expect(opened.keys, containsAll(['/dev/video0', '/dev/video2']));
    expect(opened['/dev/video0']!.closed, isTrue);
    expect(
      await const FlutterSecureStorage().read(key: CameraScan.storageKey),
      '/dev/video2',
    );
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('カメラが止まったら理由を出し、開き直せる', (tester) async {
    await openScanner(tester);
    final source = opened['/dev/video0']!;
    await tester.runAsync(() async {
      source.exit.complete(1);
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pump();
    expect(find.textContaining('カメラの映像を受け取れませんでした'), findsOneWidget);
    expect(find.textContaining('Device or resource busy'), findsOneWidget);
    expect(find.text('もう一度開く'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('カメラがなければ知らせる', (tester) async {
    CameraScan.camerasOverride = () => const [];
    await openScanner(tester);
    expect(find.textContaining('カメラが見つかりません'), findsOneWidget);
  });

  test('つながっているカメラを一覧にする（映像用だけ、番号の順）', () {
    final root = Directory.systemTemp.createTempSync('v4l');
    addTearDown(() => root.deleteSync(recursive: true));
    void add(String id, String name, String index) {
      Directory('${root.path}/$id').createSync();
      File('${root.path}/$id/name').writeAsStringSync('$name\n');
      File('${root.path}/$id/index').writeAsStringSync('$index\n');
    }

    add('video2', 'USB2.0 HD UVC WebCam', '0');
    add('video3', 'USB2.0 HD UVC WebCam', '1'); // 情報用（映像なし）
    add('video0', 'Integrated Camera', '0');
    final cameras = LinuxCamera.list(root: root.path);
    expect(cameras.map((c) => c.device), ['/dev/video0', '/dev/video2']);
    expect(cameras.first.name, 'Integrated Camera');
  });

  test('GStreamer には決まった大きさの RGBA で出させる', () {
    final args = LinuxCameraStream.arguments(
      '/dev/video2',
      width: 640,
      height: 480,
      fps: 12,
    );
    expect(args, contains('device=/dev/video2'));
    expect(
      args,
      contains(
        'video/x-raw,format=RGBA,width=640,height=480,pixel-aspect-ratio=1/1',
      ),
    );
    expect(args, contains('max-rate=12'));
  });
}
