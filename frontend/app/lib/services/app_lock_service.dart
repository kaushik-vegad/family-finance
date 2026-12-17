import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/app_lock.dart';

/// Keeps the PIN settings with the signed-in account (as a salted hash in the
/// account's own metadata), so the lock follows the person to every device
/// without any database change. Only the hash is saved, never the PIN.
class AppLockService {
  AppLockService._();

  static final AppLockService instance = AppLockService._();

  /// The current settings; null when the lock is off.
  final ValueNotifier<AppLockSettings?> settings = ValueNotifier(null);

  /// True while the app itself has opened the camera, the gallery or a file
  /// picker. Android pauses us for those, which otherwise looks exactly like
  /// the person leaving the app, and they would come back to a PIN prompt.
  bool _inOwnPicker = false;
  bool get inOwnPicker => _inOwnPicker;

  /// Runs [action] without the lock treating it as leaving the app.
  Future<T> whilePicking<T>(Future<T> Function() action) async {
    _inOwnPicker = true;
    try {
      return await action();
    } finally {
      // The resume event arrives just after the picker closes, so hold the
      // flag a moment longer.
      Future<void>.delayed(const Duration(seconds: 2), () {
        _inOwnPicker = false;
      });
    }
  }

  SupabaseClient get _client => Supabase.instance.client;

  /// Reads the settings from the signed-in account.
  void reload() {
    settings.value = AppLockSettings.fromMetadata(
        _client.auth.currentUser?.userMetadata?['app_lock']);
  }

  Future<void> _save(Object? value) async {
    final response = await _client.auth.updateUser(
      UserAttributes(data: {'app_lock': value}),
    );
    settings.value =
        AppLockSettings.fromMetadata(response.user?.userMetadata?['app_lock']);
  }

  Future<void> turnOn(String pin, int timeoutMinutes) =>
      _save(AppLockSettings.create(pin, timeoutMinutes).toMetadata());

  Future<void> changePin(String pin) {
    final current = settings.value;
    return _save(
      AppLockSettings.create(pin, current?.timeoutMinutes ?? 5).toMetadata(),
    );
  }

  Future<void> setTimeout(int minutes) {
    final current = settings.value;
    if (current == null) return Future.value();
    return _save(current.withTimeout(minutes).toMetadata());
  }

  Future<void> turnOff() => _save(null);

  /// Keeps the PIN's length once it is known, for a PIN saved before the
  /// length was. Only the number of digits is kept, never the digits.
  Future<void> rememberPinLength(int length) async {
    final current = settings.value;
    if (current == null || current.pinLength != null) return;
    try {
      await _save(current.withPinLength(length).toMetadata());
    } catch (_) {
      // Learned again at the next unlock.
    }
  }
}
