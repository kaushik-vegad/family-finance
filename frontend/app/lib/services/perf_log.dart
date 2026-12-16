import 'package:flutter/foundation.dart';

/// Times one step and prints how long it took, so a slow screen can be traced
/// to the step that costs the time. Prints nothing in a release build.
///
/// On by default in a debug build. To see the same numbers in a release
/// build, which is what an installed app really does, run it with
/// `--dart-define=PERF=true`.
///
/// Read the output with `flutter run` or `flutter logs`; every line starts
/// with [perf].
const bool perfLogging = bool.fromEnvironment('PERF', defaultValue: kDebugMode);

Future<T> timed<T>(String name, Future<T> Function() run) async {
  if (!perfLogging) return run();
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

/// Runs from the moment the app starts, so a step can report when it
/// happened rather than only how long it took.
final Stopwatch sinceStart = Stopwatch()..start();

/// Notes that something happened, and how far into the launch it was.
void mark(String name) {
  if (!perfLogging) return;
  debugPrint('[perf] $name — ${sinceStart.elapsedMilliseconds} ms since start');
}
