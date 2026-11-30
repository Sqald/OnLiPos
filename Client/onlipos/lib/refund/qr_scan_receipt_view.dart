/// レシートの QR コードをカメラで読み取り、レシート番号を返す画面。
///
/// - Android / iOS: OS の読み取り（mobile_scanner）。外側・内側のカメラを選べる
/// - OnLiPosOS: USB カメラなど（[LinuxCamera]）。映像を GStreamer で受け取り、Client の中で読む
/// - それ以外（Windows / macOS / ふつうの Linux）: カメラでは読めない。QR 対応のバーコードリーダーか手入力
///
/// どのカメラを使うかは、画面上のプルダウンで選び、次回のために覚える。
library;

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:onlipos/os/onliposos.dart';
import 'package:onlipos/scan/linux_camera.dart';
import 'package:onlipos/scan/qr_decoder.dart';
import 'package:onlipos/storage/secure_store.dart';
import 'package:onlipos/ui/app_header.dart';
import 'package:onlipos/ui/app_theme.dart';
import 'package:onlipos/ui/common.dart';

/// この端末でカメラ読み取りを使えるか（使えなければ「QRを読み取る」ボタンを出さない）
class CameraScan {
  /// テストで差し替える
  @visibleForTesting
  static bool? availableOverride;
  @visibleForTesting
  static List<LinuxCamera> Function()? camerasOverride;
  @visibleForTesting
  static Future<CameraFrameSource> Function(LinuxCamera camera)? openOverride;

  static bool get _mobile => !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  static bool get _linux => availableOverride != null || OnLiPosOS.isRunning;

  static List<LinuxCamera> linuxCameras() =>
      camerasOverride?.call() ?? LinuxCamera.list();

  static bool get available {
    if (availableOverride != null) return availableOverride!;
    if (_mobile) return true;
    // カメラ読み取りは OnLiPosOS だけ
    return OnLiPosOS.isRunning && linuxCameras().isNotEmpty;
  }

  static Future<CameraFrameSource> open(LinuxCamera camera) =>
      openOverride?.call(camera) ?? LinuxCameraStream.open(camera);

  static const storageKey = 'ScanCamera';
}

/// 読み取りに使えないとき、入力欄の説明に使う
const scannerHint = 'QR 対応のバーコードリーダーで、レシートの返品用 QR を読めます';

class QrScanReceiptView extends StatelessWidget {
  const QrScanReceiptView({super.key});

  @override
  Widget build(BuildContext context) {
    final Widget body;
    if (CameraScan._mobile) {
      body = const _MobileScanBody();
    } else if (CameraScan._linux) {
      body = const _LinuxScanBody();
    } else {
      body = EmptyState(
        icon: Icons.qr_code_scanner,
        title: 'この端末ではカメラでの読み取りを使えません',
        message: '$scannerHint。レシート番号を入力することもできます。',
        action: ElevatedButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('戻る'),
        ),
      );
    }
    return Scaffold(
      appBar: const AppHeader(
        'レシートのQRを読み取る',
        subtitle: 'レシートの返品用 QR をカメラに映してください',
      ),
      body: body,
    );
  }
}

/// カメラを選ぶ欄と、映像・案内を縦に並べる
class _ScanLayout extends StatelessWidget {
  const _ScanLayout({
    required this.picker,
    required this.preview,
    this.message,
  });

  final Widget picker;
  final Widget preview;
  final String? message;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(16),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            const Icon(Icons.videocam_outlined, color: AppColors.secondary),
            const SizedBox(width: 8),
            const Text('カメラ'),
            const SizedBox(width: 12),
            Expanded(child: picker),
          ],
        ),
        const SizedBox(height: 12),
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: ColoredBox(color: Colors.black, child: preview),
          ),
        ),
        if (message != null) ...[
          const SizedBox(height: 10),
          Text(
            message!,
            textAlign: TextAlign.center,
            style: const TextStyle(color: AppColors.secondary),
          ),
        ],
      ],
    ),
  );
}

/// 読み取る枠（真ん中の四角）
class _Guide extends StatelessWidget {
  const _Guide();

  @override
  Widget build(BuildContext context) => IgnorePointer(
    child: Center(
      child: FractionallySizedBox(
        widthFactor: 0.5,
        child: AspectRatio(
          aspectRatio: 1,
          child: DecoratedBox(
            decoration: BoxDecoration(
              border: Border.all(color: Colors.white70, width: 3),
              borderRadius: BorderRadius.circular(12),
            ),
          ),
        ),
      ),
    ),
  );
}

void _finish(BuildContext context, String text) {
  HapticFeedback.mediumImpact();
  Navigator.of(context).pop(text);
}

// ---- Android / iOS ----

class _MobileScanBody extends StatefulWidget {
  const _MobileScanBody();

  @override
  State<_MobileScanBody> createState() => _MobileScanBodyState();
}

class _MobileScanBodyState extends State<_MobileScanBody> {
  CameraFacing _facing = CameraFacing.back;
  MobileScannerController? _controller;
  bool _done = false;

  @override
  void initState() {
    super.initState();
    _restore();
  }

  Future<void> _restore() async {
    final saved = await const SecureStore().read(key: CameraScan.storageKey);
    if (!mounted) return;
    setState(() {
      _facing = saved == 'front' ? CameraFacing.front : CameraFacing.back;
      _controller = _create();
    });
  }

  MobileScannerController _create() => MobileScannerController(
    detectionSpeed: DetectionSpeed.normal,
    facing: _facing,
    formats: const [BarcodeFormat.qrCode],
  );

  Future<void> _select(CameraFacing facing) async {
    if (facing == _facing) return;
    final old = _controller;
    setState(() {
      _facing = facing;
      _controller = _create();
    });
    await old?.dispose();
    await const SecureStore().write(
      key: CameraScan.storageKey,
      value: facing == CameraFacing.front ? 'front' : 'back',
    );
  }

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  void _onDetect(BarcodeCapture capture) {
    if (_done) return;
    for (final barcode in capture.barcodes) {
      final raw = barcode.rawValue?.trim();
      if (raw != null && raw.isNotEmpty) {
        _done = true;
        _finish(context, raw);
        return;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controller;
    return _ScanLayout(
      picker: DropdownButton<CameraFacing>(
        isExpanded: true,
        value: _facing,
        items: const [
          DropdownMenuItem(value: CameraFacing.back, child: Text('外側のカメラ')),
          DropdownMenuItem(value: CameraFacing.front, child: Text('内側のカメラ')),
        ],
        onChanged: (v) => v == null ? null : _select(v),
      ),
      preview: controller == null
          ? const Center(child: CircularProgressIndicator())
          : Stack(
              fit: StackFit.expand,
              children: [
                MobileScanner(
                  key: ValueKey(_facing),
                  controller: controller,
                  onDetect: _onDetect,
                ),
                const _Guide(),
              ],
            ),
      message: '枠の中に QR が入るように映してください',
    );
  }
}

// ---- OnLiPosOS（USB カメラなど） ----

class _LinuxScanBody extends StatefulWidget {
  const _LinuxScanBody();

  @override
  State<_LinuxScanBody> createState() => _LinuxScanBodyState();
}

class _LinuxScanBodyState extends State<_LinuxScanBody> {
  List<LinuxCamera> _cameras = const [];
  LinuxCamera? _camera;
  CameraFrameSource? _source;
  StreamSubscription<Uint8List>? _subscription;
  ui.Image? _image;
  String? _error;
  bool _converting = false;
  bool _decoding = false;
  bool _done = false;
  DateTime _lastDecode = DateTime.fromMillisecondsSinceEpoch(0);

  /// 読み取りは 1秒に4回まで（画面の動きを重くしない）
  static const _decodeInterval = Duration(milliseconds: 250);

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    final cameras = CameraScan.linuxCameras();
    final saved = await const SecureStore().read(key: CameraScan.storageKey);
    if (!mounted) return;
    setState(() => _cameras = cameras);
    if (cameras.isEmpty) {
      setState(() => _error = 'カメラが見つかりません。USB カメラをつないでから開き直してください。');
      return;
    }
    await _open(
      cameras.firstWhere((c) => c.device == saved, orElse: () => cameras.first),
    );
  }

  Future<void> _open(LinuxCamera camera) async {
    await _stop();
    if (!mounted) return;
    setState(() {
      _camera = camera;
      _error = null;
    });
    try {
      final source = await CameraScan.open(camera);
      if (!mounted || _camera != camera) {
        await source.close();
        return;
      }
      _source = source;
      _subscription = source.frames.listen(_onFrame);
      unawaited(
        source.exitCode.then((code) {
          if (!mounted || _source != source || _done) return;
          setState(() {
            _error = [
              'カメラの映像を受け取れませんでした（${camera.name}）。',
              'ほかのアプリが使っていないか、つなぎ直して確かめてください。',
              if (source.errorOutput.isNotEmpty) '\n${source.errorOutput}',
            ].join('');
          });
        }),
      );
    } catch (e) {
      if (mounted) setState(() => _error = 'カメラを開けませんでした: $e');
    }
  }

  Future<void> _stop() async {
    await _subscription?.cancel();
    _subscription = null;
    final source = _source;
    _source = null;
    await source?.close();
  }

  void _onFrame(Uint8List frame) {
    final source = _source;
    if (source == null || _done) return;
    // 画面に映す（前のコマを描き終わるまでは次を描かない）
    if (!_converting) {
      _converting = true;
      ui.decodeImageFromPixels(
        frame,
        source.width,
        source.height,
        ui.PixelFormat.rgba8888,
        (image) {
          _converting = false;
          if (!mounted || _done) {
            image.dispose();
            return;
          }
          final old = _image;
          setState(() => _image = image);
          old?.dispose();
        },
      );
    }
    // QR を読む（別のスレッドで、間をあけて）
    final now = DateTime.now();
    if (!_decoding && now.difference(_lastDecode) >= _decodeInterval) {
      _decoding = true;
      _lastDecode = now;
      decodeQrInBackground(frame, source.width, source.height).then((text) {
        _decoding = false;
        if (text == null || !mounted || _done) return;
        _done = true;
        _stop();
        _finish(context, text);
      });
    }
  }

  Future<void> _select(LinuxCamera camera) async {
    if (camera == _camera) return;
    await const SecureStore().write(
      key: CameraScan.storageKey,
      value: camera.device,
    );
    await _open(camera);
  }

  @override
  void dispose() {
    _done = true;
    _stop();
    _image?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final image = _image;
    final Widget preview;
    if (_error != null) {
      preview = Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.videocam_off, color: Colors.white70, size: 48),
              const SizedBox(height: 12),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white),
              ),
              if (_camera != null) ...[
                const SizedBox(height: 16),
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.white,
                  ),
                  onPressed: () => _open(_camera!),
                  icon: const Icon(Icons.refresh),
                  label: const Text('もう一度開く'),
                ),
              ],
            ],
          ),
        ),
      );
    } else if (image == null) {
      preview = const Center(child: CircularProgressIndicator());
    } else {
      preview = Stack(
        fit: StackFit.expand,
        children: [
          RawImage(image: image, fit: BoxFit.contain),
          const _Guide(),
        ],
      );
    }
    return _ScanLayout(
      picker: DropdownButton<LinuxCamera>(
        isExpanded: true,
        value: _camera,
        hint: const Text('カメラがありません'),
        items: [
          for (final camera in _cameras)
            DropdownMenuItem(
              value: camera,
              child: Text(camera.name, overflow: TextOverflow.ellipsis),
            ),
        ],
        onChanged: _cameras.length < 2
            ? null
            : (v) => v == null ? null : _select(v),
      ),
      preview: preview,
      message: _error == null
          ? '枠の中に QR が入るように映してください。読めないときは少し離したり、明るくしたりしてください'
          : null,
    );
  }
}
