// What to say when signing in or up does not work. Pure Dart, so it can be
// tested; what the server answers is meant for developers.

/// [offline] when no answer came back, [status] and [code] as the server gave
/// them, [message] its own words for anything not known here.
String authMessage({
  required bool registering,
  bool offline = false,
  String? status,
  String? code,
  String message = '',
}) {
  if (offline) {
    return registering
        ? 'The internet connection was lost. What you typed is still here: try '
            'again when you are back online. If an email from us has arrived, '
            'your account is already made: confirm it and sign in.'
        : 'The internet connection was lost. Check it and try again.';
  }
  final text = message.toLowerCase();
  bool says(String c, String words) => code == c || text.contains(words);
  if (says('invalid_credentials', 'invalid login credentials')) {
    return 'That email or password is not right.';
  }
  if (says('email_not_confirmed', 'email not confirmed')) {
    return 'Open the email we sent you and confirm your address first, then '
        'sign in. It can be in the spam folder.';
  }
  if (says('user_already_exists', 'already registered') ||
      code == 'email_exists') {
    return 'There is already an account with this email. Sign in instead.';
  }
  if (says('over_email_send_rate_limit', 'rate limit') ||
      code == 'over_request_rate_limit' ||
      status == '429') {
    return 'Too many tries in a short time. Wait a few minutes, then try '
        'again.';
  }
  if (says('weak_password', 'weak password')) {
    return 'Choose a stronger password: longer, with letters and numbers.';
  }
  if (says('email_address_invalid', 'invalid email') ||
      text.contains('unable to validate email')) {
    return 'That email address does not look right.';
  }
  if ((int.tryParse(status ?? '') ?? 0) >= 500) {
    return 'The server could not do this just now. Try again in a few '
        'minutes.';
  }
  return message.trim().isEmpty
      ? 'That did not work. Try again.'
      : message.trim();
}
