import 'package:flutter/foundation.dart';

/// Timings for the steps the app takes, so a slow screen can be traced to the
/// step that costs the time.
///
/// Steps are always recorded, whatever the build, and the last few hundred
/// can be read in the app under "Speed check" in the account menu. Printing
/// them to the console is on in a debug build; to print them from a release
/// build as well, run with `--dart-define=PERF=true`.
const bool perfLogging = bool.fromEnvironment('PERF', defaultValue: kDebugMode);

/// Runs from the moment the app starts, so a step can report when it
/// happened rather than only how long it took.
final Stopwatch sinceStart = Stopwatch()..start();

/// One thing the app did, and what it cost.
class PerfEvent {
  PerfEvent(this.name, this.milliseconds, this.atMilliseconds,
      {this.failed = false});

  final String name;

  /// How long the step took. Null for a step that is only a moment in time.
  final int? milliseconds;

  /// How far into the launch it happened.
  final int atMilliseconds;
  final bool failed;

  @override
  String toString() {
    final when = '${(atMilliseconds / 1000).toStringAsFixed(1)}s';
    final cost = milliseconds == null ? '' : ' — ${milliseconds}ms';
    return '[$when] ${name.trim()}$cost${failed ? ' (failed)' : ''}';
  }
}

/// The most recent steps, oldest first.
final List<PerfEvent> perfEvents = <PerfEvent>[];

void _record(PerfEvent event) {
  perfEvents.add(event);
  // Keep the list from growing all session.
  if (perfEvents.length > 300) perfEvents.removeAt(0);
  if (perfLogging) debugPrint('[perf] $event');
}

/// Times one step.
Future<T> timed<T>(String name, Future<T> Function() run) async {
  final watch = Stopwatch()..start();
  var failed = false;
  try {
    return await run();
  } catch (_) {
    failed = true;
    rethrow;
  } finally {
    _record(PerfEvent(name, watch.elapsedMilliseconds,
        sinceStart.elapsedMilliseconds, failed: failed));
  }
}

/// Notes that something happened, without timing it.
void mark(String name) {
  _record(PerfEvent(name, null, sinceStart.elapsedMilliseconds));
}

/// Notes something that went wrong and was worked around, so it can be seen
/// under "Speed check" instead of vanishing. It stays on the device.
void noteProblem(String where, Object error) {
  var what = '$error'.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (what.length > 160) what = '${what.substring(0, 160)}…';
  _record(PerfEvent('problem: $where: $what', null,
      sinceStart.elapsedMilliseconds,
      failed: true));
}

/// Every step as text, ready to be copied out of the app.
String perfReport() {
  if (perfEvents.isEmpty) return 'Nothing recorded yet.';
  return perfEvents.map((event) => event.toString()).join('\n');
}
