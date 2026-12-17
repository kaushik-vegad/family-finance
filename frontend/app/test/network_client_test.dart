import 'dart:async';
import 'dart:io';

import 'package:family_finance/services/network_client_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

void main() {
  late HttpServer server;
  late Uri base;
  var reads = 0;
  var saves = 0;

  setUp(() async {
    reads = 0;
    saves = 0;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = Uri.parse('http://127.0.0.1:${server.port}');
    server.listen((request) async {
      if (request.method == 'GET') {
        reads++;
        // The first read never gets an answer, like one on a dead
        // connection. The second is answered at once.
        if (request.uri.path == '/stuck-once' && reads == 1) return;
        request.response
          ..statusCode = 200
          ..write('[]');
        await request.response.close();
      } else {
        saves++;
        // A save that never gets an answer.
      }
    });
  });

  tearDown(() async {
    await server.close(force: true);
  });

  ResilientClient client() => ResilientClient(
        readWait: const Duration(milliseconds: 300),
        retryWait: const Duration(milliseconds: 600),
      );

  test('a read that hangs is asked again and answered', () async {
    final response = await client().get(base.resolve('/stuck-once'));
    expect(response.statusCode, 200);
    expect(response.body, '[]');
    expect(reads, 2);
  });

  test('a read that answers at once is sent only once', () async {
    final response = await client().get(base.resolve('/fine'));
    expect(response.statusCode, 200);
    expect(reads, 1);
  });

  test('a save is never sent twice', () async {
    final pending = client().post(base.resolve('/save'), body: '{}');
    // It is still waiting long after a read would have been retried.
    await Future<void>.delayed(const Duration(milliseconds: 900));
    expect(saves, 1);
    unawaited(pending.then((_) {}, onError: (_) {}));
  });
}
