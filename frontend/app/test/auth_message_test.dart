import 'package:family_finance/models/auth_message.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a lost connection is said plainly, with no technical words', () {
    for (final registering in [true, false]) {
      final text = authMessage(
          registering: registering,
          offline: true,
          message: 'ClientException with SocketException: Failed host lookup');
      expect(text.contains('connection was lost'), true);
      expect(text.contains('Exception'), false);
    }
    // Sending can have worked though no answer came.
    expect(authMessage(registering: true, offline: true).contains('already'),
        true);
  });

  test('what the server says, by code or by words', () {
    String say(String? code, String message, [String status = '400']) =>
        authMessage(
            registering: true, code: code, message: message, status: status);
    expect(say('user_already_exists', ''), contains('Sign in instead'));
    expect(say(null, 'User already registered'), contains('Sign in instead'));
    expect(say('over_email_send_rate_limit', '', '429'), contains('Wait'));
    expect(say(null, '', '429'), contains('Wait'));
    expect(say(null, 'Invalid login credentials'), contains('not right'));
    expect(say('email_not_confirmed', ''), contains('confirm'));
    expect(say('weak_password', ''), contains('stronger'));
    expect(say(null, '<html>bad gateway</html>', '502'),
        contains('server could not'));
    expect(say('other', 'Signups not allowed'), 'Signups not allowed');
    expect(say(null, ''), 'That did not work. Try again.');
  });
}
