import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/auth_message.dart';
import 'connection_trouble.dart';

/// How long signing in or up may take. Longer than any answer has needed, and
/// short enough that nobody thinks the app has stopped.
const Duration authWait = Duration(seconds: 25);

/// What to tell the person about [error] from signing in or up.
String authProblem(Object error, {required bool registering}) {
  if (error is AuthException) {
    return authMessage(
      registering: registering,
      // Without a status, no answer came at all.
      offline: error is AuthRetryableFetchException && error.statusCode == null,
      status: error.statusCode,
      code: error.code,
      message: error.message,
    );
  }
  return authMessage(
    registering: registering,
    offline: isConnectionTrouble(error),
    message: 'Something went wrong: $error',
  );
}
