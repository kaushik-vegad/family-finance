import 'dart:async';
import 'dart:convert';

import 'package:family_finance/models/pending_entry.dart';
import 'package:family_finance/services/connection_trouble.dart';
import 'package:family_finance/services/local_snapshot.dart';
import 'package:family_finance/services/outbox.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;

class _Cipher extends SnapshotCipher {
  const _Cipher();
  @override
  Future<String?> seal(String text) async => base64Encode(utf8.encode(text));
  @override
  Future<String?> open(String sealed) async {
    try {
      return utf8.decode(base64Decode(sealed));
    } catch (_) {
      return null;
    }
  }
}

class _NoCipher extends SnapshotCipher {
  const _NoCipher();
  @override
  Future<String?> seal(String text) async => null;
  @override
  Future<String?> open(String sealed) async => null;
}

/// Stands in for the database: takes each reference once.
class _Server {
  bool online = true;

  /// Saves the entry but loses the answer.
  bool losesAnswers = false;
  String? refuses;
  final saved = <String>[];

  Future<SendResult> send(Map<String, dynamic> row) async {
    if (!online) return SendResult.offline;
    if (refuses != null) throw EntryRefused(refuses!);
    final ref = row['client_ref'].toString();
    if (!saved.contains(ref)) saved.add(ref);
    return losesAnswers ? SendResult.offline : SendResult.saved;
  }
}

Map<String, dynamic> row(String note) => {
      'amount_minor': 1000,
      'currency_code': 'INR',
      'description': note,
      'transaction_date': '2026-12-24',
    };

void main() {
  late _Server server;
  late String? user;
  Outbox make([SnapshotCipher cipher = const _Cipher()]) => Outbox(
      cipher: cipher,
      send: server.send,
      userId: () => user,
      retryEvery: null);

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    server = _Server();
    user = 'ana';
  });

  test('with a connection it is saved and nothing waits', () async {
    final outbox = make();
    expect(await outbox.save(row('Milk')), SaveOutcome.saved);
    expect(outbox.waiting.value, isEmpty);
  });

  test('without one it waits, survives a restart, and is saved later',
      () async {
    server.online = false;
    expect(await make().save(row('Milk')), SaveOutcome.waiting);
    final again = make();
    await again.load();
    expect(again.waiting.value.single.title, 'Milk');
    server.online = true;
    await again.sync();
    expect(again.waiting.value, isEmpty);
    expect(again.sent.value, 1);
    expect(server.saved.length, 1);
  });

  test('a lost answer does not add it twice', () async {
    final outbox = make();
    server.losesAnswers = true;
    expect(await outbox.save(row('Milk')), SaveOutcome.waiting);
    server.losesAnswers = false;
    await outbox.sync();
    expect(server.saved.length, 1);
    expect(outbox.waiting.value, isEmpty);
  });

  test('several added at once are all kept, in order', () async {
    server.online = false;
    final outbox = make();
    await Future.wait([for (var i = 0; i < 5; i++) outbox.save(row('$i'))]);
    expect([for (final e in outbox.waiting.value) e.title],
        ['0', '1', '2', '3', '4']);
  });

  test('added while others are being sent, it is not lost', () async {
    server.online = false;
    final outbox = make();
    await outbox.save(row('first'));
    final gate = Completer<void>();
    var online = false;
    final slow = Outbox(
        cipher: const _Cipher(),
        userId: () => user,
        retryEvery: null,
        send: (r) async {
          if (r['description'] == 'second' && !online) {
            return SendResult.offline;
          }
          await gate.future;
          return SendResult.saved;
        });
    final syncing = slow.sync();
    await slow.save(row('second'));
    gate.complete();
    await syncing;
    expect([for (final e in slow.waiting.value) e.title], ['second']);
    online = true;
    await slow.sync();
    expect(slow.waiting.value, isEmpty);
  });

  test('a refused one says why, does not block others, and can be removed',
      () async {
    server.online = false;
    final outbox = make();
    await outbox.save(row('Too much'));
    server
      ..online = true
      ..refuses = 'Not enough balance';
    await outbox.sync();
    expect(outbox.waiting.value.single.problem, 'Not enough balance');
    server.refuses = null;
    expect(await outbox.save(row('Milk')), SaveOutcome.saved);
    await outbox.sync();
    expect(outbox.waiting.value.single.title, 'Too much');
    expect(await outbox.remove(outbox.waiting.value.single.ref), isTrue);
    expect(outbox.waiting.value, isEmpty);
  });

  test('a refused one can be tried again', () async {
    server.online = false;
    final outbox = make();
    await outbox.save(row('Too much'));
    server
      ..online = true
      ..refuses = 'Not enough balance';
    await outbox.sync();
    server.refuses = null;
    await outbox.retry(outbox.waiting.value.single);
    expect(outbox.waiting.value, isEmpty);
    expect(server.saved.length, 1);
  });

  test('refused straight away, it is not kept', () async {
    server.refuses = 'Not enough balance';
    final outbox = make();
    await expectLater(outbox.save(row('x')), throwsA(isA<EntryRefused>()));
    expect(outbox.waiting.value, isEmpty);
  });

  test('another person does not see or send them', () async {
    server.online = false;
    final outbox = make();
    await outbox.save(row('Milk'));
    user = 'raj';
    await outbox.load();
    expect(outbox.waiting.value, isEmpty);
    server.online = true;
    await outbox.sync();
    expect(server.saved, isEmpty);
    user = 'ana';
    await outbox.load();
    expect(outbox.waiting.value.length, 1);
  });

  test('signing out clears the kept figures but not these', () async {
    server.online = false;
    final outbox = make();
    await outbox.save(row('Milk'));
    await const LocalSnapshot(cipher: _Cipher()).clearAll();
    await outbox.load();
    expect(outbox.waiting.value.length, 1);
  });

  test('where it cannot be kept, it says so', () async {
    server.online = false;
    await expectLater(make(const _NoCipher()).save(row('Milk')),
        throwsA(isA<EntryRefused>()));
  });

  test('a list that cannot be read is set aside, not written over', () async {
    SharedPreferences.setMockInitialValues({'outbox.ana': '%%%'});
    server.online = false;
    final outbox = make();
    await outbox.save(row('Milk'));
    expect(outbox.waiting.value.length, 1);
    final prefs = await SharedPreferences.getInstance();
    expect(
        [
          for (final k in prefs.getKeys())
            if (k.startsWith('outbox_unreadable.ana')) prefs.getString(k)
        ],
        ['%%%']);
  });

  test('references are proper and different', () {
    final a = newClientRef();
    expect(
        a,
        matches(RegExp(
            r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$')));
    expect(newClientRef(), isNot(a));
  });

  test('tells no connection from a refusal', () {
    expect(isConnectionTrouble(TimeoutException('x')), isTrue);
    expect(
        isConnectionTrouble(const PostgrestException(message: 'x', code: '503')),
        isTrue);
    expect(
        isConnectionTrouble(
            const PostgrestException(message: 'balance', code: 'P0001')),
        isFalse);
  });
}
