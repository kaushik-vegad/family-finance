// App lock: a PIN that has to be entered when the app is opened, or when you
// come back to it after a while.
//
// Pure Dart (no Flutter or Supabase imports) so it can be unit tested.
//
// Only a salted hash of the PIN is ever stored, never the PIN itself.

import 'dart:convert';
import 'dart:math' as math;

import 'package:crypto/crypto.dart';

/// Wrong PIN attempts allowed before the person is signed out.
const maxPinAttempts = 5;

const _rounds = 5000;

/// When to lock again after leaving the app: minutes, where 0 means as soon
/// as the app is left.
const lockTimeoutOptions = <int>[0, 1, 5, 15, 30];

String lockTimeoutLabel(int minutes) {
  if (minutes <= 0) return 'Every time I leave the app';
  if (minutes == 1) return 'After 1 minute away';
  return 'After $minutes minutes away';
}

/// A PIN is 4 to 6 digits.
bool isValidPin(String pin) => RegExp(r'^[0-9]{4,6}$').hasMatch(pin);

/// Rejects PINs that are trivial to guess: all the same digit, or a run like
/// 1234 or 4321.
bool isWeakPin(String pin) {
  if (pin.isEmpty) return true;
  if (pin.split('').every((c) => c == pin[0])) return true;
  final digits = [for (final c in pin.split('')) int.tryParse(c) ?? -1];
  var up = true;
  var down = true;
  for (var i = 1; i < digits.length; i++) {
    if (digits[i] != digits[i - 1] + 1) up = false;
    if (digits[i] != digits[i - 1] - 1) down = false;
  }
  return up || down;
}

String generateSalt([math.Random? random]) {
  final rng = random ?? math.Random.secure();
  final bytes = List<int>.generate(16, (_) => rng.nextInt(256));
  return base64UrlEncode(bytes);
}

String hashPin(String pin, String salt) {
  var digest = sha256.convert(utf8.encode('$salt:$pin'));
  for (var i = 0; i < _rounds; i++) {
    digest = sha256.convert([...digest.bytes, ...utf8.encode(salt)]);
  }
  return digest.toString();
}

class AppLockSettings {
  const AppLockSettings({
    required this.salt,
    required this.hash,
    required this.timeoutMinutes,
    this.pinLength,
  });

  factory AppLockSettings.create(String pin, int timeoutMinutes,
      [math.Random? random]) {
    final salt = generateSalt(random);
    return AppLockSettings(
      salt: salt,
      hash: hashPin(pin, salt),
      timeoutMinutes: timeoutMinutes,
      pinLength: pin.length,
    );
  }

  /// Reads the saved settings; null when there are none or they are damaged.
  static AppLockSettings? fromMetadata(Object? raw) {
    if (raw is! Map) return null;
    final salt = raw['salt'];
    final hash = raw['hash'];
    final timeout = raw['timeout_minutes'];
    if (salt is! String || hash is! String || salt.isEmpty || hash.isEmpty) {
      return null;
    }
    final minutes = timeout is num ? timeout.toInt() : 5;
    final length = raw['pin_length'];
    return AppLockSettings(
      salt: salt,
      hash: hash,
      timeoutMinutes: lockTimeoutOptions.contains(minutes) ? minutes : 5,
      pinLength: length is num && length >= 4 && length <= 6
          ? length.toInt()
          : null,
    );
  }

  final String salt;
  final String hash;
  final int timeoutMinutes;

  /// How many digits the PIN has, so the lock screen shows that many dots.
  /// Null for a PIN saved before this was kept; it is learned at the next
  /// unlock.
  final int? pinLength;

  Map<String, Object> toMetadata() => {
        'salt': salt,
        'hash': hash,
        'timeout_minutes': timeoutMinutes,
        if (pinLength != null) 'pin_length': pinLength!,
      };

  AppLockSettings withTimeout(int minutes) => AppLockSettings(
      salt: salt, hash: hash, timeoutMinutes: minutes, pinLength: pinLength);

  AppLockSettings withPinLength(int length) => AppLockSettings(
      salt: salt, hash: hash, timeoutMinutes: timeoutMinutes, pinLength: length);

  bool verify(String pin) => hashPin(pin, salt) == hash;
}

/// Whether to lock when coming back to the app, given when it was left.
bool shouldLock({
  required DateTime? leftAt,
  required DateTime now,
  required int timeoutMinutes,
}) {
  if (leftAt == null) return false;
  if (timeoutMinutes <= 0) return true;
  return now.difference(leftAt) >= Duration(minutes: timeoutMinutes);
}
