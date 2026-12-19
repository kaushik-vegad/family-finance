// Google's on-device model (Gemini Nano through ML Kit), on Android phones
// that have it. Nothing leaves the phone. Everywhere else, and on any
// failure, it simply answers "not available" so callers carry on without it.

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class OnDeviceAi {
  OnDeviceAi._();
  static final instance = OnDeviceAi._();

  static const _channel = MethodChannel('family_finance/on_device_ai');

  bool get _supportedPlatform =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.android;

  /// 'available', 'downloadable', 'downloading' or 'unavailable'.
  Future<String> status() async {
    if (!_supportedPlatform) return 'unavailable';
    try {
      return await _channel.invokeMethod<String>('status') ?? 'unavailable';
    } catch (_) {
      return 'unavailable';
    }
  }

  /// True when the model can answer now. When the phone supports it but has
  /// not fetched it yet, the download is started for next time.
  Future<bool> ready() async {
    final current = await status();
    if (current == 'downloadable') {
      try {
        await _channel.invokeMethod<void>('download');
      } catch (_) {}
    }
    return current == 'available';
  }

  /// The model's answer, or null.
  Future<String?> generate(String prompt) async {
    if (!_supportedPlatform) return null;
    try {
      return await _channel
          .invokeMethod<String>('generate', {'prompt': prompt})
          .timeout(const Duration(seconds: 45));
    } catch (_) {
      return null;
    }
  }
}
