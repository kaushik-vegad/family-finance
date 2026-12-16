import 'package:flutter/foundation.dart';

/// Times one step and prints how long it took, so a slow screen can be traced
/// to the step that costs the time. Prints nothing in a release build.
///
/// Read the output with `flutter run` or `flutter logs`; every line starts
/// with [perf].
Future<T> timed<T>(String name, Future<T> Function() run) async {
  if (!kDebugMode) return run();
  final watch = Stopwatch()..start();
  var failed = false;
  try {
    return await run();
  } catch (_) {
    failed = true;
    rethrow;
  } finally {
    debugPrint('[perf] $name: ${watch.elapsedMilliseconds} ms'
        '${failed ? ' (failed)' : ''}');
  }
}
