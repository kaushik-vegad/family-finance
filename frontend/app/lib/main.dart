import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'app.dart';
import 'services/perf_log.dart';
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
    } catch (error) {
      debugPrint('Supabase initialization failed: $error');
    }
  }

  mark('start: first screen goes up');
  runApp(FamilyFinanceApp(supabaseConfigured: configured));
}
