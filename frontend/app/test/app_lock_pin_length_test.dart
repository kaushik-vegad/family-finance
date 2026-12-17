import 'package:family_finance/models/app_lock.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a new PIN keeps its length, never its digits', () {
    final settings = AppLockSettings.create('48213', 5);
    final saved = settings.toMetadata();
    expect(saved['pin_length'], 5);
    expect(saved.values, isNot(contains('48213')));
    expect(AppLockSettings.fromMetadata(saved)!.pinLength, 5);
  });

  test('a PIN saved before the length was kept has no length yet', () {
    final old = AppLockSettings.create('1234', 5).toMetadata()
      ..remove('pin_length');
    final settings = AppLockSettings.fromMetadata(old)!;
    expect(settings.pinLength, isNull);
    // Learned at the next unlock, and kept with everything else.
    final learned = settings.withPinLength(4);
    expect(learned.pinLength, 4);
    expect(learned.verify('1234'), isTrue);
    expect(learned.timeoutMinutes, 5);
  });

  test('changing the timeout keeps the length', () {
    final settings = AppLockSettings.create('123456', 5).withTimeout(15);
    expect(settings.pinLength, 6);
    expect(settings.timeoutMinutes, 15);
  });

  test('a damaged length is ignored', () {
    final saved = AppLockSettings.create('1234', 5).toMetadata()
      ..['pin_length'] = 9;
    expect(AppLockSettings.fromMetadata(saved)!.pinLength, isNull);
  });
}
