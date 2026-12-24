import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:family_finance/models/app_lock.dart';

void main() {
  test('PINs are 4 to 6 digits', () {
    expect(isValidPin('1357'), isTrue);
    expect(isValidPin('135790'), isTrue);
    expect(isValidPin('135'), isFalse);
    expect(isValidPin('1357901'), isFalse);
    expect(isValidPin('13a7'), isFalse);
    expect(isValidPin(''), isFalse);
  });

  test('trivial PINs are weak', () {
    expect(isWeakPin('1111'), isTrue);
    expect(isWeakPin('1234'), isTrue);
    expect(isWeakPin('4321'), isTrue);
    expect(isWeakPin('123456'), isTrue);
    expect(isWeakPin('1357'), isFalse);
    expect(isWeakPin('2580'), isFalse);
  });

  test('the same PIN and salt always hash the same, and differ otherwise', () {
    expect(hashPin('1357', 'abc'), hashPin('1357', 'abc'));
    expect(hashPin('1357', 'abc'), isNot(hashPin('1358', 'abc')));
    expect(hashPin('1357', 'abc'), isNot(hashPin('1357', 'abd')));
  });

  test('settings verify only the right PIN', () {
    final settings = AppLockSettings.create('1357', 5, Random(1));
    expect(settings.verify('1357'), isTrue);
    expect(settings.verify('1358'), isFalse);
    expect(settings.verify(''), isFalse);
  });

  test('settings survive saving and loading', () {
    final settings = AppLockSettings.create('2580', 15, Random(2));
    final loaded = AppLockSettings.fromMetadata(settings.toMetadata());
    expect(loaded, isNotNull);
    expect(loaded!.timeoutMinutes, 15);
    expect(loaded.verify('2580'), isTrue);
  });

  test('missing or damaged settings load as none', () {
    expect(AppLockSettings.fromMetadata(null), isNull);
    expect(AppLockSettings.fromMetadata('x'), isNull);
    expect(AppLockSettings.fromMetadata({'salt': '', 'hash': 'h'}), isNull);
    expect(AppLockSettings.fromMetadata({'hash': 'h'}), isNull);
  });

  test('an unknown timeout falls back to five minutes', () {
    final loaded = AppLockSettings.fromMetadata(
        {'salt': 's', 'hash': 'h', 'timeout_minutes': 7});
    expect(loaded!.timeoutMinutes, 5);
  });

  test('changing the timeout keeps the PIN', () {
    final settings = AppLockSettings.create('2580', 5, Random(3));
    final changed = settings.withTimeout(30);
    expect(changed.timeoutMinutes, 30);
    expect(changed.verify('2580'), isTrue);
  });

  test('locks after the timeout, or at once when it is zero', () {
    final now = DateTime(2026, 12, 10, 12, 0);
    expect(
        shouldLock(leftAt: null, now: now, timeoutMinutes: 5), isFalse);
    expect(
        shouldLock(
            leftAt: now.subtract(const Duration(seconds: 3)),
            now: now,
            timeoutMinutes: 0),
        isTrue);
    expect(
        shouldLock(
            leftAt: now.subtract(const Duration(minutes: 4)),
            now: now,
            timeoutMinutes: 5),
        isFalse);
    expect(
        shouldLock(
            leftAt: now.subtract(const Duration(minutes: 5)),
            now: now,
            timeoutMinutes: 5),
        isTrue);
  });

  group('wrong PINs', () {
    test('five and it is over, carrying on from what was saved', () {
      final first = PinAttempts();
      for (var i = 0; i < 3; i++) {
        expect(first.miss(), isTrue);
        first.nextTry();
      }
      expect(first.left, 2);

      // The app was closed and opened again.
      final again = PinAttempts(first.failed);
      again.miss();
      again.nextTry();
      expect(again.isOut, isFalse);
      again.miss();
      expect(again.isOut, isTrue);
      expect(again.left, 0);
    });

    test('checking at 4, 5 and 6 digits is one try', () {
      final attempts = PinAttempts();
      attempts.miss();
      expect(attempts.miss(), isFalse);
      attempts.miss();
      expect(attempts.failed, 1);
    });

    test('deleting a digit and guessing again is another try', () {
      final attempts = PinAttempts();
      attempts.miss();
      attempts.nextTry();
      attempts.miss();
      expect(attempts.failed, 2);
    });

    test('the right PIN starts the count again', () {
      final attempts = PinAttempts(4)..reset();
      expect(attempts.failed, 0);
      expect(attempts.miss(), isTrue);
    });
  });
}
