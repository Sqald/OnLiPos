// キーの割り当て（特殊キーボードのキーを含む）
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:onlipos/ui/key_bindings.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  KeyDownEvent down(
    LogicalKeyboardKey key,
    PhysicalKeyboardKey physical, [
    String? character,
  ]) => KeyDownEvent(
    physicalKey: physical,
    logicalKey: key,
    character: character,
    timeStamp: Duration.zero,
  );

  test('特殊キーは割り当てられ、文字のキーや Enter は単独では割り当てられない', () {
    final f13 = KeyBindings.capture(
      down(LogicalKeyboardKey.f13, PhysicalKeyboardKey.f13),
      action: KeyAction.subtotal,
    );
    expect(f13?.usage, PhysicalKeyboardKey.f13.usbHidUsage);
    expect(f13?.keyName, 'F13');
    expect(
      KeyBindings.capture(
        down(LogicalKeyboardKey.keyA, PhysicalKeyboardKey.keyA, 'a'),
      ),
      isNull,
    );
    expect(
      KeyBindings.capture(
        down(LogicalKeyboardKey.enter, PhysicalKeyboardKey.enter),
      ),
      isNull,
    );
  });

  test('保存して読み直し、同じキーは置き換える', () async {
    final bindings = KeyBindings.instance;
    await bindings.load();
    const first = KeyBinding(
      usage: 0x00070068,
      label: 'F13',
      action: KeyAction.subtotal,
    );
    await bindings.put(first);
    await bindings.put(
      const KeyBinding(usage: 0x00070068, label: 'F13', action: 'product:4901'),
    );
    await bindings.load();
    expect(bindings.bindings.single.action, 'product:4901');
    expect(KeyAction.productCode('product:4901'), '4901');
    expect(KeyAction.label('product:4901'), '商品を1つ足す（4901）');
    expect(
      bindings.actionFor(down(LogicalKeyboardKey.f13, PhysicalKeyboardKey.f13)),
      'product:4901',
    );
    await bindings.remove(first);
    expect(bindings.bindings, isEmpty);
  });
}
