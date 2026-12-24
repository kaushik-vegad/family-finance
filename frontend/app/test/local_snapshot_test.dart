import 'dart:convert';

import 'package:family_finance/services/local_snapshot.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Stands in for the phone's key store: reversible, and not the plain text.
class _FakeCipher extends SnapshotCipher {
  const _FakeCipher();

  @override
  Future<String?> seal(String text) async =>
      base64Encode(utf8.encode(text));

  @override
  Future<String?> open(String sealed) async =>
      utf8.decode(base64Decode(sealed));
}

class _NoCipher extends SnapshotCipher {
  const _NoCipher();

  @override
  Future<String?> seal(String text) async => null;

  @override
  Future<String?> open(String sealed) async => null;
}

void main() {
  const store = LocalSnapshot(cipher: _FakeCipher());

  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('gives back what was kept', () async {
    await store.save('ana', 'home', {
      'accounts': [
        {'name': 'Bank', 'current_balance_minor': 1050}
      ]
    });
    final back = await store.load('ana', 'home') as Map<String, dynamic>;
    expect(back['accounts'][0]['current_balance_minor'], 1050);
  });

  test('never gives one person another person\'s data', () async {
    await store.save('ana', 'home', {'balance': 1});
    expect(await store.load('raj', 'home'), isNull);
  });

  test('forgets everything on clearAll', () async {
    await store.save('ana', 'home', {'balance': 1});
    await store.save('raj', 'home', {'balance': 2});
    await store.clearAll();
    expect(await store.load('ana', 'home'), isNull);
    expect(await store.load('raj', 'home'), isNull);
  });

  test('ignores what was kept too long ago', () async {
    SharedPreferences.setMockInitialValues({
      'snapshot.v${LocalSnapshot.version}.ana.home':
          base64Encode(utf8.encode(jsonEncode({
        'savedAt': '2020-01-01T00:00:00',
        'data': {'balance': 1}
      }))),
    });
    expect(await store.load('ana', 'home'), isNull);
  });

  test('what is kept is never the plain figures', () async {
    await store.save('ana', 'home', {'account': 'Salary bank'});
    final prefs = await SharedPreferences.getInstance();
    for (final key in prefs.getKeys()) {
      expect(prefs.getString(key), isNot(contains('Salary bank')));
    }
  });

  test('keeps nothing where it cannot be encrypted', () async {
    await const LocalSnapshot(cipher: _NoCipher())
        .save('ana', 'home', {'balance': 1});
    expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);
  });

  test('removes what an earlier version kept, and nothing else', () async {
    SharedPreferences.setMockInitialValues({
      'snapshot.v1.ana.home': '{"balance":1}',
      'welcome_seen_ana': true,
    });
    await store.save('ana', 'home', {'balance': 2});
    await store.removeOldVersions();
    final keys = (await SharedPreferences.getInstance()).getKeys();
    expect(keys, isNot(contains('snapshot.v1.ana.home')));
    expect(keys, contains('welcome_seen_ana'));
    expect(await store.load('ana', 'home'), isNotNull);
  });
}
