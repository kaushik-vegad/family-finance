// The connection to Supabase on a phone.
//
// The speed log showed what made the app feel slow: not slow answers, which
// mostly come back in under two seconds, but answers that never came. The
// first request after opening the app waited 40 seconds and then failed; six
// reads once all hung for 13 seconds and failed together; others sat for 16
// and 30 seconds. A request on a connection that has died waits until the
// phone gives up on it, which can take that long.
//
// So a read that has had no answer in [readWait] is taken as stuck, not
// slow, and asked again once on a fresh connection. Only reads are asked
// again: asking twice changes nothing. A save is never sent twice, because a
// save that did arrive would then be written twice.

import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import 'perf_log.dart';

http.Client? createNetworkClient() => ResilientClient();

class ResilientClient extends http.BaseClient {
  /// The waits can be shortened, for tests.
  ResilientClient({
    this.readWait = const Duration(seconds: 8),
    this.retryWait = const Duration(seconds: 15),
  }) {
    _open();
  }

  /// Ordinary reads come back in well under two seconds, so one still
  /// waiting after this long is stuck.
  final Duration readWait;

  /// The second try gets longer: by then the connection is new.
  final Duration retryWait;

  late HttpClient _io;
  late http.Client _client;

  void _open() {
    _io = HttpClient()
      // Give up on reaching the server quickly rather than after the phone's
      // own, much longer limit.
      ..connectionTimeout = const Duration(seconds: 6)
      // Do not hold idle connections for long: after the phone sleeps or
      // changes network, an old one is the most likely to be dead.
      ..idleTimeout = const Duration(seconds: 10);
    _client = IOClient(_io);
  }

  /// Moves later requests to new connections. The old ones are left to finish
  /// whatever is still under way on them, so no save is cut off.
  void _reopen() {
    final old = _io;
    _open();
    old.close();
  }

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final isRead = request.method == 'GET' || request.method == 'HEAD';
    if (!isRead || request is! http.Request) {
      return _client.send(request);
    }

    // Taken before sending: a request can only be sent once.
    final again = _copy(request);
    try {
      return await _client.send(request).timeout(readWait);
    } catch (error) {
      if (!_isConnectionTrouble(error)) rethrow;
      mark('network: a read got no answer (${error.runtimeType}), '
          'asked again on a new connection');
      _reopen();
      return _client.send(again).timeout(retryWait);
    }
  }

  static bool _isConnectionTrouble(Object error) =>
      error is TimeoutException ||
      error is SocketException ||
      error is HandshakeException ||
      error is HttpException ||
      error is http.ClientException;

  static http.Request _copy(http.Request request) {
    final copy = http.Request(request.method, request.url)
      ..headers.addAll(request.headers)
      ..followRedirects = request.followRedirects
      ..maxRedirects = request.maxRedirects
      ..persistentConnection = request.persistentConnection;
    if (request.bodyBytes.isNotEmpty) copy.bodyBytes = request.bodyBytes;
    return copy;
  }

  @override
  void close() {
    _client.close();
  }
}
