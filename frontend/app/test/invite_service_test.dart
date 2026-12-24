import 'package:family_finance/services/invite_service.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('says who invited you, where and as what', () {
    final invite = WorkspaceInvite.fromRow(const {
      'id': '1',
      'household_name': 'Vegad Family',
      'invited_role': 'viewer',
      'invited_by_name': 'Kaushik',
    });
    expect(invite.title, 'Kaushik invited you to Vegad Family');
    expect(invite.roleText, contains('viewer'));
  });

  test('works without the name of the person who invited', () {
    final invite = WorkspaceInvite.fromRow(const {
      'id': '1',
      'household_name': 'Vegad Family',
      'invited_role': 'member',
      'invited_by_name': null,
    });
    expect(invite.title, 'You are invited to Vegad Family');
  });

  test('the message names the email to sign in with, and the link if any', () {
    final plain = inviteMessage(
        workspace: 'Vegad Family', email: 'a@example.com', appLink: '');
    expect(plain, contains('a@example.com'));
    expect(plain, isNot(contains('Get the app')));
    final linked = inviteMessage(
        workspace: 'Vegad Family',
        email: 'a@example.com',
        appLink: 'https://example.com');
    expect(linked, contains('Get the app: https://example.com'));
  });
}
