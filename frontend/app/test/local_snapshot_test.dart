import 'dart:convert';

import 'package:family_finance/services/local_snapshot.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const store = LocalSnapshot();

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
          jsonEncode({'savedAt': '2020-01-01T00:00:00', 'data': {'balance': 1}}),
    });
    expect(await store.load('ana', 'home'), isNull);
  });
}
