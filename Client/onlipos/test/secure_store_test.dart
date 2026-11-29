import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onlipos/storage/secure_store.dart';

void main() {
  late Directory dir;
  late File keyFile;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('secure_store_test');
    keyFile = File('${dir.path}/key');
    final random = Random.secure();
    keyFile.writeAsStringSync(
      '${base64Encode(List.generate(32, (_) => random.nextInt(256)))}\n',
    );
  });

  tearDown(() {
    SecureStore.backend = null;
    dir.deleteSync(recursive: true);
  });

  test('OnLiPosOS: 暗号化したファイルに保存し、別のインスタンスから読める', () async {
    final file = File('${dir.path}/client/secure-store');
    SecureStore.backend = EncryptedFileBackend(file: file, keyFile: keyFile);
    const store = SecureStore();
    await Future.wait([
      store.write(key: 'LoginToken', value: 'secret-token'),
      store.write(key: 'AccessUrl', value: 'https://pos.example.com'),
      store.write(key: 'StoreName', value: '本店'),
    ]);
    await store.write(key: 'StoreName', value: null);

    final text = file.readAsStringSync();
    expect(text, startsWith('onlipos-store1:'));
    expect(text, isNot(contains('secret-token')));

    final reopened = EncryptedFileBackend(file: file, keyFile: keyFile);
    expect(await reopened.read('LoginToken'), 'secret-token');
    expect(await reopened.read('AccessUrl'), 'https://pos.example.com');
    expect(await reopened.read('StoreName'), isNull);
  });

  test('OnLiPosOS: 鍵が違えば読めない', () async {
    final file = File('${dir.path}/secure-store');
    await EncryptedFileBackend(
      file: file,
      keyFile: keyFile,
    ).write('LoginToken', 'secret-token');

    final otherKey = File('${dir.path}/other')
      ..writeAsStringSync(base64Encode(List.filled(32, 7)));
    expect(
      EncryptedFileBackend(file: file, keyFile: otherKey).read('LoginToken'),
      throwsA(anything),
    );
  });

  test('ふつうの端末では OS の保管領域を使う', () async {
    FlutterSecureStorage.setMockInitialValues({'LoginToken': 'abc'});
    SecureStore.backend = const PlatformSecureBackend();
    expect(await const SecureStore().read(key: 'LoginToken'), 'abc');
  });

  test('お試し起動ではメモリにだけ持つ', () async {
    final memory = MemorySecureBackend();
    SecureStore.backend = memory;
    await const SecureStore().write(key: 'LoginToken', value: 'x');
    expect(memory.values, {'LoginToken': 'x'});
  });
}
