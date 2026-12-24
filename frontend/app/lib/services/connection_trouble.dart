import 'dart:async';

import 'package:http/http.dart' as http;
import 'package:supabase_flutter/supabase_flutter.dart';

/// Whether [error] means that the server could not be reached or could not
/// answer just now, so that the same request may well work later. A refusal
/// (not enough balance, no permission) is not.
bool isConnectionTrouble(Object error) {
  if (error is TimeoutException ||
      error is http.ClientException ||
      error is AuthRetryableFetchException) {
    return true;
  }
  if (error is PostgrestException) {
    final code = error.code ?? '';
    return const {
      // The gateway, or the database behind it, is away.
      '500', '502', '503', '504', '520', '521', '522', '523', '524', '544',
      'PGRST000', 'PGRST001', 'PGRST002', 'PGRST003',
      // The sign-in is being renewed.
      '401', 'PGRST301', 'PGRST303',
      // Busy: stopped by a time limit, a deadlock, or a restart.
      '57014', '40001', '40P01', '55P03', '57P01', '57P03', '53300',
    }.contains(code);
  }
  // Named, because these types do not exist on the web.
  final text = error.toString();
  return text.contains('SocketException') ||
      text.contains('HandshakeException') ||
      text.contains('HttpException');
}
