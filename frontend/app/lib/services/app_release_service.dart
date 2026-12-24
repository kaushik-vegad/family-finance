import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/app_release.dart';
import 'perf_log.dart';

/// Looks up the newest version, for the message on Home and for the link in
/// invite messages. Announced with tools/announce_release.sql.
class AppReleaseService {
  static const _channel = MethodChannel('family_finance/share');
  static const _laterKey = 'app_release.later';

  /// Null when none has been announced or it cannot be read.
  Future<AppRelease?> newest() async {
    try {
      return AppRelease.fromRow(await Supabase.instance.client
          .from('app_release')
          .select('version_code, version_name, download_url, notes')
          .maybeSingle());
    } catch (error) {
      noteProblem('app release: newest', error);
      return null;
    }
  }

  /// The newest version, when this phone has an older one. The website is
  /// always the newest.
  Future<AppRelease?> update() async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return null;
    final release = await newest();
    if (release == null) return null;
    try {
      final info = await PackageInfo.fromPlatform();
      final prefs = await SharedPreferences.getInstance();
      return release.isNewsFor(info.buildNumber,
              dismissed: prefs.getInt(_laterKey))
          ? release
          : null;
    } catch (error) {
      noteProblem('app release: update', error);
      return null;
    }
  }

  /// Says no more about this version; the next one is announced again.
  Future<void> later(AppRelease release) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setInt(_laterKey, release.versionCode);
    } catch (error) {
      noteProblem('app release: later', error);
    }
  }

  /// Opens the download in the browser.
  Future<bool> open(AppRelease release) async {
    try {
      return await _channel
              .invokeMethod<bool>('open', {'url': release.downloadUrl}) ??
          false;
    } catch (error) {
      noteProblem('app release: open', error);
      return false;
    }
  }
}
