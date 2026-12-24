// The last data the app showed, kept on the phone so it can open on it at
// once instead of waiting for the network.
//
// What is kept is what the person has already seen, keyed by who they are, so
// one person's figures are never shown to another who signs in on the same
// phone. Signing out clears it. It is shown only behind the PIN lock, and
// the fresh data replaces it as soon as it arrives.
//
// It is encrypted with a key that the phone's own key store holds and never
// hands out. Where there is no such store (the web), nothing is kept.

import 'dart:convert';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Encrypts what is kept. Null means it cannot, and then nothing is kept.
abstract class SnapshotCipher {
  const SnapshotCipher();

  Future<String?> seal(String text);
  Future<String?> open(String sealed);
}

/// Android's key store, through the app's own code (SnapshotCrypto.kt).
class DeviceSnapshotCipher extends SnapshotCipher {
  const DeviceSnapshotCipher();

  static const _channel = MethodChannel('family_finance/snapshot_crypto');

  Future<String?> _call(String method, String text) async {
    if (kIsWeb) return null;
    try {
      return await _channel.invokeMethod<String>(method, {'text': text});
    } catch (_) {
      return null;
    }
  }

  @override
  Future<String?> seal(String text) => _call('seal', text);

  @override
  Future<String?> open(String sealed) => _call('open', sealed);
}

class LocalSnapshot {
  const LocalSnapshot({this.cipher = const DeviceSnapshotCipher()});

  final SnapshotCipher cipher;

  /// Raised whenever what is kept changes shape, so an old snapshot from an
  /// earlier version of the app is ignored rather than misread.
  static const int version = 2;

  static const String _any = 'snapshot.';
  static const String _prefix = '${_any}v$version.';

  static String _key(String userId, String name) => '$_prefix$userId.$name';

  /// Keeps [data], which must be plain JSON: maps, lists, strings, numbers.
  /// A failure here costs nothing but the next quick start.
  Future<void> save(String userId, String name, Object data) async {
    try {
      final sealed = await cipher.seal(jsonEncode({
        'savedAt': DateTime.now().toIso8601String(),
        'data': data,
      }));
      if (sealed == null) return;
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_key(userId, name), sealed);
    } catch (_) {
      // Nothing to do: the app works the same without it.
    }
  }

  /// What was kept under [name] for this person, or null if nothing was, or
  /// it was kept more than [maxAge] ago.
  Future<Object?> load(
    String userId,
    String name, {
    Duration maxAge = const Duration(days: 7),
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final sealed = prefs.getString(_key(userId, name));
      if (sealed == null) return null;
      final raw = await cipher.open(sealed);
      if (raw == null) return null;
      final decoded = jsonDecode(raw) as Map<String, dynamic>;
      final savedAt = DateTime.tryParse(decoded['savedAt']?.toString() ?? '');
      if (savedAt == null || DateTime.now().difference(savedAt) > maxAge) {
        return null;
      }
      return decoded['data'];
    } catch (_) {
      return null;
    }
  }

  /// Removes what an earlier version kept unencrypted. Called at the start.
  Future<void> removeOldVersions() =>
      _removeWhere((key) => key.startsWith(_any) && !key.startsWith(_prefix));

  /// Forgets everything kept, for every person. Called on signing out.
  Future<void> clearAll() => _removeWhere((key) => key.startsWith(_any));

  Future<void> _removeWhere(bool Function(String key) test) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      for (final key in prefs.getKeys().toList()) {
        if (test(key)) await prefs.remove(key);
      }
    } catch (_) {}
  }
}
