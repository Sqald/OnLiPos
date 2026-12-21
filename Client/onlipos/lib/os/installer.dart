/// OnLiPosOS のインストール（書き込む部分は OS の `/usr/sbin/onliposos-install`）。
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// ディスクの中の1つの領域（パーティション）
class DiskPart {
  const DiskPart({
    required this.path,
    required this.bytes,
    this.fstype = '',
    this.label = '',
    this.partLabel = '',
  });

  factory DiskPart.fromJson(Map<String, dynamic> json) => DiskPart(
    path: json['path'] as String,
    bytes: (json['bytes'] as num?)?.toInt() ?? 0,
    fstype: (json['fstype'] as String?) ?? '',
    label: (json['label'] as String?) ?? '',
    partLabel: (json['partlabel'] as String?) ?? '',
  );

  final String path;
  final int bytes;
  final String fstype;
  final String label;
  final String partLabel;

  /// 何が入っていそうか（Windows / Linux など / OnLiPosOS）
  String? get system {
    final names = '$label $partLabel'.toLowerCase();
    if (names.contains('onliposos') || label.startsWith('ONLIPOS-EF')) {
      return 'OnLiPosOS';
    }
    if (fstype == 'BitLocker') return 'Windows（BitLocker で暗号化）';
    if (fstype == 'ntfs' || partLabel.startsWith('Microsoft')) {
      return 'Windows';
    }
    if (const {
      'ext2',
      'ext3',
      'ext4',
      'btrfs',
      'xfs',
      'swap',
      'crypto_LUKS',
      'linux_raid_member',
      'LVM2_member',
    }.contains(fstype)) {
      return 'Linux など';
    }
    return null;
  }

  String get description {
    final kind = switch (fstype) {
      '' => '中身不明',
      'vfat' => 'FAT（EFI など）',
      'ntfs' => 'NTFS',
      'BitLocker' => 'BitLocker',
      'crypto_LUKS' => '暗号化（LUKS）',
      'swap' => 'スワップ',
      'linux_raid_member' => 'RAID',
      _ => fstype,
    };
    final name = label.isNotEmpty ? label : partLabel;
    return [
      formatBytes(bytes),
      kind,
      if (name.isNotEmpty) '「$name」',
    ].join('  ');
  }
}

String formatBytes(int bytes) {
  final gb = bytes / 1000 / 1000 / 1000;
  if (gb >= 1000) return '${(gb / 1000).toStringAsFixed(1)} TB';
  if (gb >= 10) return '${gb.toStringAsFixed(0)} GB';
  if (gb >= 1) return '${gb.toStringAsFixed(1)} GB';
  return '${(bytes / 1000 / 1000).toStringAsFixed(0)} MB';
}

class InstallDisk {
  const InstallDisk({
    required this.path,
    required this.bytes,
    this.model = '',
    this.transport = '',
    this.fstype = '',
    this.parts = const [],
  });

  factory InstallDisk.fromJson(Map<String, dynamic> json) => InstallDisk(
    path: json['path'] as String,
    bytes: (json['bytes'] as num).toInt(),
    model: (json['model'] as String?) ?? '',
    transport: (json['tran'] as String?) ?? '',
    fstype: (json['fstype'] as String?) ?? '',
    parts: [
      for (final p in (json['parts'] as List? ?? const []))
        DiskPart.fromJson(p as Map<String, dynamic>),
    ],
  );

  final String path;
  final int bytes;
  final String model;

  /// nvme / sata / usb など
  final String transport;

  /// 領域に分けずにディスク全体を使っているときの中身
  final String fstype;
  final List<DiskPart> parts;

  String get sizeLabel => formatBytes(bytes);

  String get kindLabel => switch (transport) {
    'nvme' => 'SSD（NVMe）',
    'sata' || 'ata' => 'SSD / HDD（SATA）',
    'usb' => 'USB 接続のディスク',
    'mmc' => 'eMMC',
    _ => 'ディスク',
  };

  bool get isEmpty => parts.isEmpty && fstype.isEmpty;

  /// いまの中身のまとめ（例: Windows（BitLocker で暗号化）・Linux など）
  String get contentsLabel {
    if (isEmpty) return '空（何も入っていません）';
    if (parts.isEmpty) return 'ディスク全体: $fstype';
    final systems = {
      for (final p in parts)
        if (p.system != null) p.system!,
    };
    // BitLocker の Windows には、ふつうの Windows の領域（予約領域など）も含まれる
    if (systems.contains('Windows（BitLocker で暗号化）')) systems.remove('Windows');
    final summary = systems.isEmpty ? '中身不明' : systems.join('・');
    return '$summary・領域 ${parts.length} 個';
  }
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

  /// 2台なら同じ中身を持たせる（ミラー）。[provision] はゼロタッチ設定ファイル（1台分の JSON）。
  /// 入れた OS の最初の起動で、Client がネットワークの設定と端末の登録を行う
  Stream<InstallEvent> run(List<String> disks, {String? provision});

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
  Stream<InstallEvent> run(List<String> disks, {String? provision}) async* {
    // 設定ファイルは自分だけが読める一時フォルダーに置き、インストーラー（root）が写してから調べる
    Directory? tempDir;
    final args = <String>[];
    if (provision != null) {
      tempDir = await Directory.systemTemp.createTemp('onlipos-provision');
      final file = File('${tempDir.path}/provision.json');
      await file.writeAsString(provision);
      args.addAll(['--provision', file.path]);
    }
    try {
      yield* _run([...disks, ...args]);
    } finally {
      await tempDir?.delete(recursive: true);
    }
  }

  Stream<InstallEvent> _run(List<String> arguments) async* {
    final process = await Process.start('sudo', [
      '-n',
      _command,
      'run',
      ...arguments,
    ]);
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
