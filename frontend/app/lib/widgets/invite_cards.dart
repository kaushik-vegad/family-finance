import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../services/invite_service.dart';
import '../theme/app_theme.dart';

/// Opens the share menu with the invite message, or says it was copied.
Future<void> shareInvite(
  BuildContext context, {
  required String workspace,
  required String email,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  final service = InviteService();
  final opened = await service
      .share(await service.messageFor(workspace: workspace, email: email));
  if (!opened) {
    messenger.showSnackBar(const SnackBar(
        content: Text('Message copied. Paste it in WhatsApp or email.')));
  }
}

/// "Kaushik invited you to Vegad Family", with Join and Decline.
class InviteCard extends StatefulWidget {
  const InviteCard({
    super.key,
    required this.invite,
    required this.onJoined,
    required this.onGone,
  });

  final WorkspaceInvite invite;

  /// Called with the id of the workspace joined.
  final Future<void> Function(String householdId) onJoined;

  /// The invite was declined, or is no longer open.
  final VoidCallback onGone;

  @override
  State<InviteCard> createState() => _InviteCardState();
}

const _joinedButNotOpen =
    'You joined, but it could not be opened. Close the app and open it again.';

class _InviteCardState extends State<InviteCard> {
  bool _busy = false;

  void _show(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _join() async {
    setState(() => _busy = true);
    var joined = false;
    try {
      final id = await InviteService().join(widget.invite);
      joined = true;
      await widget.onJoined(id);
    } on PostgrestException catch (error) {
      _show(joined ? _joinedButNotOpen : error.message);
      widget.onGone();
    } catch (error) {
      _show(joined
          ? _joinedButNotOpen
          : 'Could not join. Check your connection and try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _decline() async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Decline this invite?'),
        content: Text('You will need a new invite to join '
            '${widget.invite.workspace} later.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Keep')),
          FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Decline')),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await InviteService().decline(widget.invite);
      _show('Invite declined.');
      widget.onGone();
    } on PostgrestException catch (error) {
      _show(error.message);
      widget.onGone();
    } catch (error) {
      _show('Could not decline. Check your connection and try again.');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => SoftCard(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Icon(Icons.mail_outline_rounded,
                    color: AppColors.violet, size: 22),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(widget.invite.title,
                          style: const TextStyle(
                              fontWeight: FontWeight.w800, fontSize: 15.5)),
                      const SizedBox(height: 2),
                      Text(
                          '${widget.invite.roleText} Your personal accounts '
                          'stay private.',
                          style: const TextStyle(
                              color: AppColors.inkSoft, fontSize: 12.5)),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                Expanded(
                  child: OutlinedButton(
                    onPressed: _busy ? null : _decline,
                    child: const Text('Decline'),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: FilledButton(
                    onPressed: _busy ? null : _join,
                    child: Text(_busy ? 'Wait…' : 'Join'),
                  ),
                ),
              ],
            ),
          ],
        ),
      );
}
