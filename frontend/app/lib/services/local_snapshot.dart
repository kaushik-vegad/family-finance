// The last data the app showed, kept on the phone so it can open on it at
// once instead of waiting for the network.
//
// What is kept is what the person has already seen, keyed by who they are, so
// one person's figures are never shown to another who signs in on the same
// phone. Signing out clears it. It is shown only behind the PIN lock, and
// the fresh data replaces it as soon as it arrives.

import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

class LocalSnapshot {
  const LocalSnapshot();

  /// Raised whenever what is kept changes shape, so an old snapshot from an
  /// earlier version of the app is ignored rather than misread.
  static const int version = 1;

  static const String _prefix = 'snapshot.v$version.';

  static String _key(String userId, String name) => '$_prefix$userId.$name';

  /// Keeps [data], which must be plain JSON: maps, lists, strings, numbers.
  /// A failure here costs nothing but the next quick start.
  Future<void> save(String userId, String name, Object data) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _key(userId, name),
        jsonEncode({
          'savedAt': DateTime.now().toIso8601String(),
          'data': data,
        }),
      );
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
      final raw = prefs.getString(_key(userId, name));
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

  /// Forgets everything kept, for every person. Called on signing out.
  Future<void> clearAll() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      for (final key in prefs.getKeys().toList()) {
        if (key.startsWith('snapshot.')) await prefs.remove(key);
      }
    } catch (_) {}
  }
}
