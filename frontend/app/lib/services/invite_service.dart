import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'app_release_service.dart';
import 'perf_log.dart';

/// An invite waiting for the signed-in person.
class WorkspaceInvite {
  const WorkspaceInvite({
    required this.id,
    required this.workspace,
    required this.role,
    required this.invitedBy,
  });

  factory WorkspaceInvite.fromRow(Map<String, dynamic> row) => WorkspaceInvite(
        id: row['id'].toString(),
        workspace: row['household_name']?.toString() ?? 'Family Workspace',
        role: row['invited_role']?.toString() ?? 'member',
        invitedBy: (row['invited_by_name']?.toString() ?? '').trim(),
      );

  final String id;
  final String workspace;
  final String role;
  final String invitedBy;

  /// "Kaushik invited you to Vegad Family".
  String get title =>
      '${invitedBy.isEmpty ? 'You are' : invitedBy} invited '
      '${invitedBy.isEmpty ? '' : 'you '}to $workspace';

  /// What joining lets them do.
  String get roleText => switch (role) {
        'admin' => 'As an admin: add and edit entries, and manage members.',
        'viewer' => 'As a viewer: look, without changing anything.',
        _ => 'As a member: add and edit entries.',
      };
}

/// The message sent to someone who has been invited. [appLink] is where to get
/// the app, when known.
String inviteMessage({
  required String workspace,
  required String email,
  String appLink = '',
}) =>
    'I have invited you to "$workspace" on Family Finance.\n\n'
    '${appLink.isEmpty ? '' : 'Get the app: $appLink\n'}'
    'Sign in, or sign up, with $email and tap Join. You do not need a code. '
    'The invite is open for 7 days.';

class InviteService {
  static const _channel = MethodChannel('family_finance/share');

  SupabaseClient get _client => Supabase.instance.client;

  /// Invites waiting for this person. Empty when they cannot be read, so the
  /// app also works before the database has been updated.
  Future<List<WorkspaceInvite>> waitingForMe() async {
    try {
      final rows = await _client.rpc('my_household_invites');
      return [
        for (final row in rows as List)
          WorkspaceInvite.fromRow(Map<String, dynamic>.from(row as Map)),
      ];
    } catch (error) {
      noteProblem('invites: waiting for me', error);
      return const [];
    }
  }

  /// Joins and returns the workspace's id.
  Future<String> join(WorkspaceInvite invite) async {
    final id = await _client.rpc('answer_household_invite',
        params: {'p_invite_id': invite.id, 'p_join': true});
    return id.toString();
  }

  Future<void> decline(WorkspaceInvite invite) async {
    await _client.rpc('answer_household_invite',
        params: {'p_invite_id': invite.id, 'p_join': false});
  }

  /// Creates the invite and emails it. Returns whether the email was sent;
  /// if not, the invite is there all the same.
  Future<bool> invite({
    required String householdId,
    required String email,
    required String role,
  }) async {
    await _client.rpc('invite_household_member', params: {
      'p_household_id': householdId,
      'p_email': email,
      'p_role': role,
    });
    try {
      final response = await _client.functions.invoke('send-invite', body: {
        'household_id': householdId,
        'email': email,
      }).timeout(const Duration(seconds: 30));
      final data = response.data;
      if (data is Map && data['sent'] == true) return true;
      noteProblem('invites: email', data ?? 'no answer');
    } catch (error) {
      noteProblem('invites: email', error);
    }
    return false;
  }

  /// The message for this invite, with the link to the app if there is one.
  Future<String> messageFor(
      {required String workspace, required String email}) async {
    final release = await AppReleaseService().newest();
    return inviteMessage(
        workspace: workspace,
        email: email,
        appLink: release?.downloadUrl ?? '');
  }

  /// Opens the phone's share menu (WhatsApp, Messages, email). Returns false
  /// when there is none, as in a browser: the message is copied instead.
  Future<bool> share(String message) async {
    if (!kIsWeb) {
      try {
        final opened =
            await _channel.invokeMethod<bool>('text', {'text': message});
        if (opened == true) return true;
      } catch (error) {
        noteProblem('invites: share menu', error);
      }
    }
    await Clipboard.setData(ClipboardData(text: message));
    return false;
  }
}
