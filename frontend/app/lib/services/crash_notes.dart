import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'perf_log.dart';

/// Why the app closed by itself last time.
class CrashNote {
  const CrashNote(this.at, this.reason, this.details);

  final DateTime at;

  /// 'error', 'native', 'stuck', 'start' or 'memory'.
  final String reason;
  final String details;

  String get words => switch (reason) {
        'stuck' => 'The app stopped answering last time, so Android closed it.',
        'memory' => 'The phone ran out of memory last time, so Android closed '
            'the app.',
        _ => 'The app closed by itself last time because of an error.',
      };

  /// To be copied and sent to whoever looks after the app. It holds no names
  /// or amounts.
  String get report => 'Family Finance closed: $reason\n$at\n$details';
}

/// Asks Android once per start. Null when nothing went wrong.
class CrashNotes {
  const CrashNotes._();

  static final ValueNotifier<CrashNote?> last = ValueNotifier(null);

  static Future<void> load() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      final raw = await const MethodChannel('family_finance/crash')
          .invokeMethod<String>('last');
      if (raw == null) return;
      final parts = raw.split('|');
      if (parts.length < 3) return;
      final note = CrashNote(
        DateTime.fromMillisecondsSinceEpoch(int.tryParse(parts[0]) ?? 0),
        parts[1],
        parts.sublist(2).join('|'),
      );
      noteProblem('last time the app closed: ${note.reason}', note.details);
      last.value = note;
    } catch (failure) {
      noteProblem('crash notes', failure);
    }
  }
}
