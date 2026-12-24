import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'perf_log.dart';
import '../models/app_lock.dart';

/// Keeps the PIN settings on this phone only, as a salted hash, never the PIN.
///
/// They used to be kept in the account's own details, which travel inside the
/// sign-in token: a 4 to 6 digit PIN can be worked out from its hash, so the
/// hash must not leave the phone. An older one is moved here and removed from
/// the account the first time this version runs. Each device has its own PIN.
class AppLockService {
  AppLockService._();

  static final AppLockService instance = AppLockService._();

  /// The current settings; null when the lock is off.
  final ValueNotifier<AppLockSettings?> settings = ValueNotifier(null);

  /// True while the app itself has opened the camera, the gallery, a file
  /// picker or the save dialog. Android pauses us for those, which otherwise
  /// looks exactly like the person leaving the app, and they would come back
  /// to a PIN prompt.
  bool _picking = false;

  /// Paused for one of those and not resumed yet. Kept until the app is
  /// back, however long Android takes to say so (a fixed delay was not
  /// always enough).
  bool _awayForPicker = false;

  bool get inOwnPicker => _picking || _awayForPicker;

  /// The lock calls this when the app is paused while picking.
  void pausedForPicker() => _awayForPicker = true;

  /// The lock calls this when the app is back from a picker.
  void backFromPicker() => _awayForPicker = false;

  /// Runs [action] without the lock treating it as leaving the app.
  Future<T> whilePicking<T>(Future<T> Function() action) async {
    _picking = true;
    try {
      return await action();
    } finally {
      _picking = false;
    }
  }

  static const _leftAtKey = 'app_lock_left_at';

  /// When the app was last left (not for a picker), kept on the phone, so
  /// that reopening it after Android closed it (Back on the home screen,
  /// swiping it away, low memory) follows the same "after N minutes" rule
  /// as coming back to it.
  Future<void> rememberLeftAt(DateTime when) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_leftAtKey, when.millisecondsSinceEpoch);
    } catch (failure) {
      noteProblem('app lock: rememberLeftAt', failure);
    }
  }

  Future<DateTime?> lastLeftAt() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final ms = prefs.getInt(_leftAtKey);
      return ms == null ? null : DateTime.fromMillisecondsSinceEpoch(ms);
    } catch (failure) {
      noteProblem('app lock: lastLeftAt', failure);
      return null;
    }
  }

  SupabaseClient get _client => Supabase.instance.client;

  SharedPreferences? _prefs;

  /// Call once before the first screen, so that the lock can be decided
  /// without waiting and nothing shows before it.
  Future<void> init() async {
    try {
      _prefs = await SharedPreferences.getInstance();
    } catch (failure) {
      noteProblem('app lock: init', failure);
      // The account's older setting, if any, still applies (see [reload]).
    }
  }

  String? get _userId => _client.auth.currentUser?.id;

  static String _settingsKey(String userId) => 'app_lock.settings.$userId';
  static String _failedKey(String userId) => 'app_lock.failed.$userId';
  static String _fingerprintKey(String userId) =>
      'app_lock.fingerprint.$userId';

  /// Saved in place of the settings when the lock is turned off, so that an
  /// older setting in the account is not picked up again.
  static const _off = 'off';

  /// Reads the settings for the signed-in person from this phone.
  void reload() {
    final user = _client.auth.currentUser;
    final prefs = _prefs;
    if (user == null) {
      settings.value = null;
      return;
    }
    final inAccount = user.userMetadata?['app_lock'];
    final saved = prefs?.getString(_settingsKey(user.id));
    if (prefs == null || saved == null) {
      settings.value = AppLockSettings.fromMetadata(inAccount);
      if (prefs != null && inAccount != null) unawaited(_moveFromAccount());
      return;
    }
    settings.value = _decode(saved);
    // Left over from when there was no connection to remove it.
    if (inAccount != null) unawaited(_removeFromAccount());
  }

  static AppLockSettings? _decode(String saved) {
    if (saved == _off) return null;
    try {
      return AppLockSettings.fromMetadata(jsonDecode(saved));
    } catch (_) {
      return null;
    }
  }

  Future<void> _moveFromAccount() async {
    final userId = _userId;
    final current = settings.value;
    if (userId == null) return;
    // On the phone first: the account's copy goes only once this one is safe.
    try {
      await _write(userId, current);
    } catch (failure) {
      noteProblem('app lock: moveFromAccount', failure);
      return;
    }
    await _removeFromAccount();
  }

  bool _removing = false;

  Future<void> _removeFromAccount() async {
    if (_removing) return;
    _removing = true;
    try {
      await _client.auth.updateUser(UserAttributes(data: {'app_lock': null}));
    } catch (failure) {
      noteProblem('app lock: removeFromAccount', failure);
      // No connection: tried again the next time the settings are read.
    } finally {
      _removing = false;
    }
  }

  Future<void> _write(String userId, AppLockSettings? value) async {
    final prefs = _prefs ??= await SharedPreferences.getInstance();
    final saved = await prefs.setString(_settingsKey(userId),
        value == null ? _off : jsonEncode(value.toMetadata()));
    if (!saved) throw StateError('The PIN could not be saved on this phone.');
  }

  Future<void> _save(AppLockSettings? value) async {
    final userId = _userId;
    if (userId == null) throw StateError('You are not signed in.');
    await _write(userId, value);
    settings.value = value;
    if (_client.auth.currentUser?.userMetadata?['app_lock'] != null) {
      unawaited(_removeFromAccount());
    }
  }

  Future<void> turnOn(String pin, int timeoutMinutes) async {
    await _save(AppLockSettings.create(pin, timeoutMinutes));
    await saveFailedAttempts(0);
  }

  Future<void> changePin(String pin) => _save(
      AppLockSettings.create(pin, settings.value?.timeoutMinutes ?? 5));

  Future<void> setTimeout(int minutes) async {
    final current = settings.value;
    if (current == null) return;
    await _save(current.withTimeout(minutes));
  }

  Future<void> turnOff() async {
    await _save(null);
    await setFingerprint(false);
  }

  /// Whether a fingerprint may be used in place of the PIN on this phone.
  bool get fingerprintOn {
    final userId = _userId;
    return userId != null &&
        settings.value != null &&
        _prefs?.getBool(_fingerprintKey(userId)) == true;
  }

  Future<void> setFingerprint(bool on) async {
    final userId = _userId;
    if (userId == null) return;
    final prefs = _prefs ??= await SharedPreferences.getInstance();
    if (on) {
      await prefs.setBool(_fingerprintKey(userId), true);
    } else {
      await prefs.remove(_fingerprintKey(userId));
    }
  }

  /// "Forgot PIN": the password is asked for next, and then a new PIN can be
  /// chosen. Without this the forgotten one would be asked for again.
  /// Call it after signing out.
  Future<void> forgetPin(String userId) async {
    try {
      await _write(userId, null);
      await _prefs?.remove(_failedKey(userId));
      await _prefs?.remove(_fingerprintKey(userId));
    } catch (failure) {
      noteProblem('app lock: forgetPin', failure);
      // The old PIN simply stays.
    }
  }

  /// Wrong PINs so far, kept through closing the app.
  int get failedAttempts {
    final userId = _userId;
    return userId == null ? 0 : _prefs?.getInt(_failedKey(userId)) ?? 0;
  }

  Future<void> saveFailedAttempts(int count) async {
    final userId = _userId;
    if (userId == null) return;
    try {
      final prefs = _prefs ??= await SharedPreferences.getInstance();
      await prefs.setInt(_failedKey(userId), count);
    } catch (failure) {
      noteProblem('app lock: saveFailedAttempts', failure);
    }
  }

  /// Keeps the PIN's length once it is known, for a PIN saved before the
  /// length was. Only the number of digits is kept, never the digits.
  Future<void> rememberPinLength(int length) async {
    final current = settings.value;
    if (current == null || current.pinLength != null) return;
    try {
      await _save(current.withPinLength(length));
    } catch (failure) {
      noteProblem('app lock: rememberPinLength', failure);
      // Learned again at the next unlock.
    }
  }
}
