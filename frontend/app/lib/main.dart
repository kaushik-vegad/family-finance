import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'app.dart';
import 'services/app_lock_service.dart';
import 'services/local_snapshot.dart';
import 'services/outbox.dart';
import 'services/perf_log.dart';
import 'services/reminder_alert_service.dart';
import 'services/network_client_stub.dart'
    if (dart.library.io) 'services/network_client_io.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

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
      });
    } catch (error) {
      debugPrint('Supabase initialization failed: $error');
    }
  }

  // Figures kept unencrypted by an earlier version.
  unawaited(const LocalSnapshot().removeOldVersions());

  // The PIN is kept on the phone: read it before anything is drawn.
  if (configured) await AppLockService.instance.init();

  mark('start: first screen goes up');
  runApp(FamilyFinanceApp(supabaseConfigured: configured));
}
