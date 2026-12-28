import 'dart:async';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/foundation.dart' show kReleaseMode;
import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'app.dart';
import 'services/app_lock_service.dart';
import 'services/crash_notes.dart';
import 'services/local_snapshot.dart';
import 'services/outbox.dart';
import 'services/perf_log.dart';
import 'services/reminder_alert_service.dart';
import 'services/network_client_stub.dart'
    if (dart.library.io) 'services/network_client_io.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // An error nobody expected is noted under "Speed check" and the app carries
  // on, instead of it being lost.
  final shown = FlutterError.onError;
  FlutterError.onError = (details) {
    noteProblem('screen', details.exception);
    shown?.call(details);
  };
  PlatformDispatcher.instance.onError = (error, stack) {
    noteProblem('not handled', error);
    debugPrint('$error\n$stack');
    return true;
  };
  // In place of a blank grey area.
  if (kReleaseMode) {
    ErrorWidget.builder = (_) => const Directionality(
          textDirection: TextDirection.ltr,
          child: Material(
            color: Colors.transparent,
            child: Center(
              child: Padding(
                padding: EdgeInsets.all(16),
                child: Text(
                  'This part could not be shown. Go back and open it again.',
                  textAlign: TextAlign.center,
                ),
              ),
            ),
          ),
        );
  }

  const supabaseUrl = String.fromEnvironment('SUPABASE_URL');
  const supabasePublishableKey = String.fromEnvironment(
    'SUPABASE_PUBLISHABLE_KEY',
  );

  var configured = false;
  if (supabaseUrl.isNotEmpty && supabasePublishableKey.isNotEmpty) {
    try {
      await timed(
          'start: connect to Supabase',
          () => Supabase.initialize(
                url: supabaseUrl,
                publishableKey: supabasePublishableKey,
                // On a phone, reads that hang on a dead connection are asked
                // again on a new one instead of waiting up to a minute.
                httpClient: createNetworkClient(),
              ));
      configured = true;
      // However someone signs out (the menu, the lock screen, too many wrong
      // PINs), the figures and reminders kept on this phone
      // go with them.
      Supabase.instance.client.auth.onAuthStateChange.listen((state) {
        if (state.event == AuthChangeEvent.signedOut) {
          const LocalSnapshot().clearAll();
          unawaited(ReminderAlertService.instance.signedOut());
          // Entries not saved yet stay on the phone, out of sight, until the
          // same person signs in again.
          unawaited(Outbox.instance.load());
        }
      }, onError: (Object error) {
        // Renewing the sign-in without a connection: tried again by itself.
        noteProblem('sign-in', error);
      });
    } catch (error) {
      debugPrint('Supabase initialization failed: $error');
    }
  }

  // Figures kept unencrypted by an earlier version.
  unawaited(const LocalSnapshot().removeOldVersions());

  // The PIN is kept on the phone: read it before anything is drawn.
  if (configured) await AppLockService.instance.init();

  unawaited(CrashNotes.load());

  mark('start: first screen goes up');
  runApp(FamilyFinanceApp(supabaseConfigured: configured));
}
