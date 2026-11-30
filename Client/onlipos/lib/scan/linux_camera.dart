/// OnLiPosOS（Linux）のカメラ。USB カメラなど、Linux の標準のカメラ（V4L2）として見えるものを使う。
///
/// 映像は GStreamer（`gst-launch-1.0`）で受け取り、決まった大きさの RGBA の1コマずつにして
/// 標準出力から読む（OnLiPosOS には GStreamer を入れてある）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart';

class LinuxCamera {
  const LinuxCamera({required this.device, required this.name});

  /// /dev/video0 など
  final String device;
  final String name;

  static const sysfs = '/sys/class/video4linux';

  /// つながっているカメラ。1台のカメラが映像用・情報用の複数の機器に見えることがあるので、
  /// 映像用（index が 0）だけにする
  static List<LinuxCamera> list({String root = sysfs}) {
    final dir = Directory(root);
    if (!dir.existsSync()) return const [];
    final cameras = <LinuxCamera>[];
    for (final entry in dir.listSync()) {
      final id = entry.uri.pathSegments.where((s) => s.isNotEmpty).last;
      if (!RegExp(r'^video\d+$').hasMatch(id)) continue;
      String read(String name) {
        try {
          return File('${entry.path}/$name').readAsStringSync().trim();
        } on FileSystemException {
          return '';
        }
      }

      final index = read('index');
      if (index.isNotEmpty && index != '0') continue;
      final name = read('name');
      cameras.add(
        LinuxCamera(device: '/dev/$id', name: name.isEmpty ? id : name),
      );
    }
    int number(LinuxCamera c) =>
        int.tryParse(c.device.replaceAll(RegExp(r'\D'), '')) ?? 0;
    cameras.sort((a, b) => number(a).compareTo(number(b)));
    return cameras;
  }

  @override
  bool operator ==(Object other) =>
      other is LinuxCamera && other.device == device;

  @override
  int get hashCode => device.hashCode;
}

/// カメラの映像（RGBA の1コマずつ）。テストでは差し替える
abstract class CameraFrameSource {
  int get width;
  int get height;
  Stream<Uint8List> get frames;
  Future<int> get exitCode;
  String get errorOutput;
  Future<void> close();
}

class LinuxCameraStream implements CameraFrameSource {
  LinuxCameraStream._(this._process, this.width, this.height);

  static const command = 'gst-launch-1.0';

  final Process _process;
  @override
  final int width;
  @override
  final int height;
  final _frames = StreamController<Uint8List>.broadcast();
  final _stderr = StringBuffer();

  @override
  Stream<Uint8List> get frames => _frames.stream;

  /// 終わったときの理由（エラーの出力）
  @override
  String get errorOutput => _stderr.toString().trim();

  @override
  Future<int> get exitCode => _process.exitCode;

  /// GStreamer に渡す引数。MJPEG しか出せないカメラもあるので decodebin で受ける
  @visibleForTesting
  static List<String> arguments(
    String device, {
    required int width,
    required int height,
    required int fps,
  }) => [
    '-q',
    'v4l2src',
    'device=$device',
    '!',
    'decodebin',
    '!',
    'videoconvert',
    '!',
    'videoscale',
    '!',
    'videorate',
    'max-rate=$fps',
    '!',
    'video/x-raw,format=RGBA,width=$width,height=$height,pixel-aspect-ratio=1/1',
    '!',
    'fdsink',
    'fd=1',
    'sync=false',
  ];

  static Future<LinuxCameraStream> open(
    LinuxCamera camera, {
    int width = 640,
    int height = 480,
    int fps = 12,
  }) async {
    final process = await Process.start(
      command,
      arguments(camera.device, width: width, height: height, fps: fps),
    );
    final stream = LinuxCameraStream._(process, width, height);
    stream._listen();
    return stream;
  }

  void _listen() {
    final frameSize = width * height * 4;
    final buffer = BytesBuilder(copy: false);
    _process.stdout.listen(
      (chunk) {
        buffer.add(chunk);
        if (buffer.length < frameSize) return;
        final bytes = buffer.takeBytes();
        // たまったうちの最後の1コマだけを使う（遅れを持ち越さない）
        final frames = bytes.length ~/ frameSize;
        final start = (frames - 1) * frameSize;
        final rest = bytes.length - frames * frameSize;
        if (!_frames.isClosed) {
          _frames.add(Uint8List.sublistView(bytes, start, start + frameSize));
        }
        if (rest > 0) {
          buffer.add(Uint8List.sublistView(bytes, bytes.length - rest));
        }
      },
      onDone: () {
        if (!_frames.isClosed) _frames.close();
      },
    );
    _process.stderr.transform(utf8.decoder).listen((text) {
      if (_stderr.length < 4000) _stderr.write(text);
    });
  }

  @override
  Future<void> close() async {
    _process.kill();
    if (!_frames.isClosed) await _frames.close();
  }
}
