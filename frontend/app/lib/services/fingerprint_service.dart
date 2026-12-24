import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart';

import 'app_lock_service.dart';
import 'perf_log.dart';

enum FingerprintAnswer {
  ok,

  /// Cancelled, no match, or not possible just now.
  no,

  /// A fingerprint was added to the phone since this was turned on.
  changed,
}

/// The phone's own fingerprint prompt. Android 11 and later.
class FingerprintService {
  const FingerprintService();

  static const _channel = MethodChannel('family_finance/fingerprint');

  /// True when the phone has a fingerprint set up that can be used.
  Future<bool> available() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return false;
    try {
      return await _channel.invokeMethod<bool>('available') ?? false;
    } catch (error) {
      noteProblem('fingerprint: available', error);
      return false;
    }
  }

  Future<FingerprintAnswer> ask() => _ask('ask');

  /// Accepts the fingerprints that are on the phone now.
  Future<FingerprintAnswer> turnOn() => _ask('turnOn');

  Future<FingerprintAnswer> _ask(String method) async {
    try {
      // Some phones pause the app behind the prompt; that is not leaving it.
      final answer = await AppLockService.instance
          .whilePicking(() => _channel.invokeMethod<String>(method));
      return switch (answer) {
        'ok' => FingerprintAnswer.ok,
        'changed' => FingerprintAnswer.changed,
        _ => FingerprintAnswer.no,
      };
    } catch (error) {
      noteProblem('fingerprint: $method', error);
      return FingerprintAnswer.no;
    }
  }
}
