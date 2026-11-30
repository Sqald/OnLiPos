/// OnLiPosOS のインストール（書き込む部分は OS の `/usr/sbin/onliposos-install`）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

class InstallDisk {
  const InstallDisk({
    required this.path,
    required this.bytes,
    this.model = '',
    this.transport = '',
  });

  factory InstallDisk.fromJson(Map<String, dynamic> json) => InstallDisk(
    path: json['path'] as String,
    bytes: (json['bytes'] as num).toInt(),
    model: (json['model'] as String?) ?? '',
    transport: (json['tran'] as String?) ?? '',
  );

  final String path;
  final int bytes;
  final String model;

  /// nvme / sata / usb など
  final String transport;

  String get sizeLabel {
    final gb = bytes / 1000 / 1000 / 1000;
    return gb >= 1000
        ? '${(gb / 1000).toStringAsFixed(1)} TB'
        : '${gb.toStringAsFixed(0)} GB';
  }

  String get kindLabel => switch (transport) {
    'nvme' => 'SSD（NVMe）',
    'sata' || 'ata' => 'SSD / HDD（SATA）',
    'usb' => 'USB 接続のディスク',
    'mmc' => 'eMMC',
    _ => 'ディスク',
  };
}

class InstallerInfo {
  const InstallerInfo({required this.tpm, required this.disks});

  factory InstallerInfo.fromJson(Map<String, dynamic> json) => InstallerInfo(
    tpm: json['tpm'] == true,
    disks: [
      for (final d in (json['disks'] as List? ?? const []))
        InstallDisk.fromJson(d as Map<String, dynamic>),
    ],
  );

  /// TPM があれば、ディスクを暗号化して起動時に自動で開く
  final bool tpm;
  final List<InstallDisk> disks;
}

sealed class InstallEvent {
  const InstallEvent();

  /// インストーラーの1行を読む（関係のない行は null）
  static InstallEvent? parse(String line) {
    final step = RegExp(r'^STEP (\d+)/(\d+) (.+)$').firstMatch(line);
    if (step != null) {
      return InstallStep(
        int.parse(step.group(1)!),
        int.parse(step.group(2)!),
        step.group(3)!,
      );
    }
    if (line.startsWith('RECOVERY ')) {
      return InstallRecoveryKey(line.substring(9).trim());
    }
    if (line.trim() == 'DONE') return const InstallDone();
    if (line.startsWith('ERROR ')) return InstallFailed(line.substring(6));
    return null;
  }
}

class InstallStep extends InstallEvent {
  const InstallStep(this.index, this.total, this.label);
  final int index;
  final int total;
  final String label;
}

class InstallRecoveryKey extends InstallEvent {
  const InstallRecoveryKey(this.key);
  final String key;
}

class InstallDone extends InstallEvent {
  const InstallDone();
}

class InstallFailed extends InstallEvent {
  const InstallFailed(this.message);
  final String message;
}

/// インストーラーの呼び出し（テストで差し替える）
abstract class InstallerBackend {
  Future<InstallerInfo> info();
  Stream<InstallEvent> run(String disk);

  static InstallerBackend instance = const ProcessInstallerBackend();
}

/// USB 起動のときだけ、pos ユーザーに sudo でインストーラーを動かす権限がある
class ProcessInstallerBackend implements InstallerBackend {
  const ProcessInstallerBackend();

  static const _command = '/usr/sbin/onliposos-install';

  @override
  Future<InstallerInfo> info() async {
    final result = await Process.run('sudo', ['-n', _command, 'info']);
    if (result.exitCode != 0) {
      throw Exception('ディスクの一覧を読めませんでした: ${result.stderr}');
    }
    return InstallerInfo.fromJson(
      jsonDecode(result.stdout as String) as Map<String, dynamic>,
    );
  }

  @override
  Stream<InstallEvent> run(String disk) async* {
    final process = await Process.start('sudo', ['-n', _command, 'run', disk]);
    unawaited(process.stderr.drain<void>());
    var finished = false;
    await for (final line
        in process.stdout
            .transform(utf8.decoder)
            .transform(const LineSplitter())) {
      final event = InstallEvent.parse(line);
      if (event == null) continue;
      if (event is InstallDone || event is InstallFailed) finished = true;
      yield event;
    }
    final code = await process.exitCode;
    if (!finished) {
      yield InstallFailed('インストーラーが途中で終わりました（終了コード $code）');
    }
  }
}
