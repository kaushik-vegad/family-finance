import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/pending_entry.dart';
import 'connection_trouble.dart';
import 'local_snapshot.dart';
import 'perf_log.dart';

enum SendResult {
  saved,

  /// No answer: it may or may not have arrived. Safe to send again.
  offline,
}

enum SaveOutcome {
  saved,

  /// Kept on the phone until there is a connection.
  waiting,
}

/// The database said no.
class EntryRefused implements Exception {
  const EntryRefused(this.message);

  final String message;

  @override
  String toString() => message;
}

/// Saves entries, and keeps those that could not be sent.
///
/// Every entry carries its own reference (client_ref) and the database takes
/// each reference once, so sending one again after a lost answer never adds it
/// twice. The list is encrypted, belongs to the person who made it, and stays
/// on the phone through signing out, so that nothing typed is lost.
class Outbox {
  Outbox({
    this.cipher = const DeviceSnapshotCipher(),
    Future<SendResult> Function(Map<String, dynamic> row)? send,
    String? Function()? userId,
    this.retryEvery = const Duration(seconds: 45),
  })  : _send = send ?? _sendToServer,
        _userId = userId ?? _signedInUser;

  static final Outbox instance = Outbox();

  final SnapshotCipher cipher;
  final Future<SendResult> Function(Map<String, dynamic> row) _send;
  final String? Function() _userId;

  /// How often waiting entries are tried while the app is open; null for
  /// never by itself.
  final Duration? retryEvery;

  /// The signed-in person's entries that are not saved yet.
  final ValueNotifier<List<PendingEntry>> waiting = ValueNotifier(const []);

  /// Goes up by the number of waiting entries that were saved.
  final ValueNotifier<int> sent = ValueNotifier(0);

  Timer? _timer;
  bool _syncing = false;
  String? _sending;

  static String? _signedInUser() =>
      Supabase.instance.client.auth.currentUser?.id;

  static String _key(String userId) => 'outbox.$userId';

  /// One change to the list at a time, so that none overwrites another.
  Future<void> _tail = Future.value();

  Future<T> _locked<T>(Future<T> Function() action) {
    final done = _tail.then((_) => action());
    _tail = done.then((_) {}, onError: (Object _) {});
    return done;
  }

  Future<List<PendingEntry>> _read(String userId) async {
    final prefs = await SharedPreferences.getInstance();
    final sealed = prefs.getString(_key(userId));
    if (sealed == null) return [];
    final text = await cipher.open(sealed) ?? await cipher.open(sealed);
    try {
      return [
        for (final item in jsonDecode(text!) as List)
          if (PendingEntry.fromJson(item) case final entry?) entry,
      ];
    } catch (error) {
      // Never written over: set aside, in case it can be read after all.
      noteProblem('outbox: could not read the list', error);
      await prefs.setString(
          'outbox_unreadable.$userId.${DateTime.now().millisecondsSinceEpoch}',
          sealed);
      await prefs.remove(_key(userId));
      return [];
    }
  }

  /// False when it could not be kept.
  Future<bool> _write(String userId, List<PendingEntry> list) async {
    final prefs = await SharedPreferences.getInstance();
    if (list.isEmpty) {
      await prefs.remove(_key(userId));
    } else {
      final sealed =
          await cipher.seal(jsonEncode([for (final e in list) e.toJson()]));
      if (sealed == null || !await prefs.setString(_key(userId), sealed)) {
        return false;
      }
    }
    _show(userId, list);
    return true;
  }

  void _show(String? userId, List<PendingEntry> list) {
    if (_userId() != userId) return;
    waiting.value = List.unmodifiable(list);
    final retry = retryEvery;
    final any = list.any((e) => e.problem == null);
    if (!any || retry == null) {
      _timer?.cancel();
      _timer = null;
    } else {
      _timer ??= Timer.periodic(retry, (_) => sync());
    }
  }

  /// Reads the list of whoever is signed in now.
  Future<void> load() => _locked(() async {
        final userId = _userId();
        try {
          _show(userId, userId == null ? const [] : await _read(userId));
        } catch (error) {
          noteProblem('outbox: load', error);
        }
      });

  /// Saves [row] now, or keeps it for later when there is no connection.
  /// Throws [EntryRefused] when the database does not accept it.
  Future<SaveOutcome> save(Map<String, dynamic> row) async {
    final userId = _userId();
    if (userId == null) throw const EntryRefused('You are not signed in.');
    final entry = PendingEntry(
        row: {...row, 'client_ref': row['client_ref'] ?? newClientRef()});
    if (await _send(entry.row) == SendResult.saved) return SaveOutcome.saved;
    final kept = await _locked(() async =>
        _write(userId, [...await _read(userId), entry]));
    if (!kept) {
      throw const EntryRefused('There is no connection, and it could not be '
          'kept on this device. Check Transactions before trying again.');
    }
    return SaveOutcome.waiting;
  }

  /// Sends what is waiting, oldest first. Stops when there is no connection.
  Future<void> sync() async {
    final userId = _userId();
    if (_syncing || userId == null) return;
    _syncing = true;
    var count = 0;
    try {
      final todo = await _locked(() => _read(userId));
      for (final entry in todo) {
        if (entry.problem != null) continue;
        if (_userId() != userId) break;
        String? problem;
        _sending = entry.ref;
        try {
          if (await _send(entry.row) == SendResult.offline) break;
          count++;
        } on EntryRefused catch (refused) {
          problem = refused.message;
        } finally {
          _sending = null;
        }
        await _change(
            userId, entry.ref, problem == null ? null : entry.withProblem(problem));
      }
    } catch (error) {
      noteProblem('outbox: sync', error);
    } finally {
      _syncing = false;
      if (count > 0) sent.value += count;
    }
  }

  /// Puts [next] in place of the entry, or removes it when null.
  Future<bool> _change(String userId, String ref, PendingEntry? next) =>
      _locked(() async => _write(userId, [
            for (final e in await _read(userId))
              if (e.ref != ref) e else if (next != null) next,
          ]));

  /// Drops an entry for good. False when it is being sent right now.
  Future<bool> remove(String ref) async {
    final userId = _userId();
    if (userId == null || _sending == ref) return false;
    return _change(userId, ref, null);
  }

  /// Tries a refused entry again.
  Future<void> retry(PendingEntry entry) async {
    final userId = _userId();
    if (userId == null) return;
    await _change(userId, entry.ref, entry.withProblem(null));
    await sync();
  }

  static Future<SendResult> _sendToServer(Map<String, dynamic> row) async {
    final client = Supabase.instance.client;
    try {
      await client
          .from('transactions')
          .insert(row)
          .timeout(const Duration(seconds: 15));
      return SendResult.saved;
    } catch (error) {
      if (isConnectionTrouble(error)) return SendResult.offline;
      if (error is PostgrestException &&
          error.code == '23505' &&
          error.message.contains('client_ref')) {
        return SendResult.saved; // An earlier try had arrived.
      }
      // An earlier try may have arrived, with something else in the way now:
      // the money is spent, for one, because this very entry spent it.
      try {
        final found = await client
            .from('transactions')
            .select('id')
            .eq('created_by', row['created_by'] as Object)
            .eq('client_ref', row['client_ref'] as Object)
            .limit(1);
        if (found.isNotEmpty) return SendResult.saved;
      } catch (again) {
        if (isConnectionTrouble(again)) return SendResult.offline;
      }
      throw EntryRefused(
          error is PostgrestException ? error.message : error.toString());
    }
  }
}
