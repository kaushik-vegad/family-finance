import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../services/invite_service.dart';
import '../services/perf_log.dart';
import '../theme/app_theme.dart';
import 'invite_cards.dart';

/// One person in the workspace, as the Members page shows them.
class MemberRow {
  const MemberRow({
    required this.userId,
    required this.name,
    required this.role,
    required this.isSelf,
    required this.canRemove,
    this.canBe = const [],
  });

  final String userId;
  final String name;
  final String role;
  final bool isSelf;
  final bool canRemove;

  /// The roles this person can be switched to, by whoever is looking.
  final List<String> canBe;

  MemberRow withRole(String role) => MemberRow(
        userId: userId,
        name: name,
        role: role,
        isSelf: isSelf,
        canRemove: canRemove,
        canBe: canBe,
      );
}

/// Members & invite, as a full-height page: the workspace, who is in it,
/// and an invite form. Removing someone is left to [onRemove], which asks
/// first; so is leaving, to [onLeave]. Without [canManage] it only shows who
/// is in it, and lets the person leave.
class MembersSheet extends StatefulWidget {
  const MembersSheet({
    super.key,
    required this.householdId,
    required this.householdName,
    required this.currency,
    required this.members,
    required this.onRemove,
    required this.onLeave,
    this.canManage = false,
    this.canInviteAdmins = false,
  });

  final String householdId;
  final String householdName;
  final String currency;
  final List<MemberRow> members;

  /// Asks, removes, and returns true when the person was removed.
  final Future<bool> Function(MemberRow member) onRemove;

  /// Asks, and leaves the workspace.
  final Future<void> Function() onLeave;

  /// Owners and admins: roles, removing and invites.
  final bool canManage;

  /// Owners may also invite admins.
  final bool canInviteAdmins;

  @override
  State<MembersSheet> createState() => _MembersSheetState();
}

class _MembersSheetState extends State<MembersSheet> {
  final _email = TextEditingController();
  String _role = 'member';
  bool _busy = false;

  /// Who was just invited.
  String? _readyFor;

  /// Whether they also got an email.
  bool _emailed = false;
  late List<MemberRow> _members = widget.members;

  /// Invites sent and not used yet.
  List<Map<String, dynamic>> _invites = const [];

  @override
  void initState() {
    super.initState();
    if (widget.canManage) _loadInvites();
  }

  Future<void> _loadInvites() async {
    try {
      final rows = await Supabase.instance.client.rpc(
          'household_pending_invites',
          params: {'p_household_id': widget.householdId});
      if (!mounted) return;
      setState(() => _invites = [
            for (final row in rows as List)
              Map<String, dynamic>.from(row as Map),
          ]);
    } catch (error) {
      // The page works without the list.
      noteProblem('members: waiting invites', error);
    }
  }

  Future<void> _cancelInvite(Map<String, dynamic> invite) async {
    try {
      await Supabase.instance.client.rpc('cancel_household_invite',
          params: {'p_invite_id': invite['id']});
      _show('Invite for ${invite['invite_email']} cancelled.');
      if (mounted && _readyFor == invite['invite_email']) {
        setState(() => _readyFor = null);
      }
    } on PostgrestException catch (error) {
      _show(error.message);
    } catch (error) {
      _show('Could not cancel the invite: $error');
    }
    await _loadInvites();
  }

  Future<void> _setRole(MemberRow member, String role) async {
    try {
      await Supabase.instance.client.rpc('set_household_member_role', params: {
        'p_household_id': widget.householdId,
        'p_user_id': member.userId,
        'p_role': role,
      });
      if (!mounted) return;
      setState(() => _members = [
            for (final m in _members)
              m.userId == member.userId ? m.withRole(role) : m,
          ]);
      _show('${member.name} is now ${_roleLook(role).$1.toLowerCase()}.');
      await _loadInvites();
    } on PostgrestException catch (error) {
      _show(error.message);
    } catch (error) {
      _show('Could not change the role: $error');
    }
  }

  /// "3 days", "today".
  String _endsIn(Object? raw) {
    final end = DateTime.tryParse(raw?.toString() ?? '');
    if (end == null) return '';
    final days = end.difference(DateTime.now()).inDays;
    if (days <= 0) return ' · ends today';
    return ' · ends in $days ${days == 1 ? 'day' : 'days'}';
  }

  @override
  void dispose() {
    _email.dispose();
    super.dispose();
  }

  void _show(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _share(String email) =>
      shareInvite(context, workspace: widget.householdName, email: email);

  Future<void> _invite() async {
    final email = _email.text.trim().toLowerCase();
    if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email)) {
      _show('Enter the email address they sign in with.');
      return;
    }
    setState(() => _busy = true);
    try {
      final emailed = await InviteService().invite(
          householdId: widget.householdId, email: email, role: _role);
      if (!mounted) return;
      setState(() {
        _readyFor = email;
        _emailed = emailed;
        _email.clear();
      });
      _loadInvites();
    } on PostgrestException catch (error) {
      _show(error.message);
    } catch (error) {
      _show('Could not create the invite: $error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _remove(MemberRow member) async {
    final removed = await widget.onRemove(member);
    if (removed && mounted) {
      setState(() => _members =
          _members.where((m) => m.userId != member.userId).toList());
    }
  }

  (String, Color, Color) _roleLook(String role) => switch (role) {
        'owner' => ('Owner', const Color(0xFFF3EEFF), AppColors.violet),
        'admin' => ('Admin', const Color(0xFFE0F2FE), const Color(0xFF0369A1)),
        'viewer' => ('Viewer', const Color(0xFFF1F0F7), AppColors.inkSoft),
        _ => ('Member', const Color(0xFFDCFCE7), const Color(0xFF15803D)),
      };

  String _roleWords(String role) => switch (role) {
        'owner' => 'Manages everything',
        'admin' => 'Manages accounts and people',
        'viewer' => 'Can only look',
        _ => 'Can add and edit entries',
      };

  Widget _card({required Widget child, EdgeInsets? padding}) => Container(
        padding: padding ?? const EdgeInsets.all(16),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(24),
          border: Border.all(color: AppColors.outline.withValues(alpha: 0.9)),
          boxShadow: appCardShadow,
        ),
        child: child,
      );

  Widget _roleChip(String value, String label) {
    final on = _role == value;
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: ChoiceChip(
        label: Text(label),
        selected: on,
        showCheckmark: false,
        selectedColor: AppColors.violet,
        materialTapTargetSize: MaterialTapTargetSize.padded,
        labelStyle: TextStyle(
          color: on ? Colors.white : AppColors.ink,
          fontWeight: FontWeight.w600,
        ),
        onSelected: (_) => setState(() => _role = value),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding:
          EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 24),
        children: [
          const Text('Members',
              style: TextStyle(fontWeight: FontWeight.w700, fontSize: 22)),
          const Text('Who shares this workspace.',
              style: TextStyle(color: AppColors.inkSoft, fontSize: 13)),
          const SizedBox(height: 14),
          Container(
            padding: const EdgeInsets.all(16),
            decoration: BoxDecoration(
              gradient: AppGradients.heroSoft,
              borderRadius: BorderRadius.circular(24),
              border:
                  Border.all(color: AppColors.outline.withValues(alpha: 0.9)),
            ),
            child: Row(
              children: [
                Container(
                  width: 42,
                  height: 42,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.8),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: const Icon(Icons.family_restroom_rounded,
                      color: AppColors.violet),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(widget.householdName,
                          style: const TextStyle(
                              fontWeight: FontWeight.w700, fontSize: 16)),
                      Text(
                          'Shared accounts, budget and goals · '
                          '${widget.currency}',
                          style: const TextStyle(
                              color: AppColors.inkSoft, fontSize: 12.5)),
                    ],
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          _card(
            padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Padding(
                  padding: const EdgeInsets.only(top: 8, bottom: 4),
                  child: Text('Members · ${_members.length}',
                      style: const TextStyle(
                          fontWeight: FontWeight.w700, fontSize: 15)),
                ),
                for (final (i, m) in _members.indexed) ...[
                  if (i > 0)
                    const Divider(
                        height: 1, thickness: 1, color: Color(0xFFF0EFFA)),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Row(
                      children: [
                        CircleAvatar(
                          radius: 19,
                          backgroundColor:
                              AppColors.violet.withValues(alpha: 0.12),
                          child: Text(
                            m.name.isEmpty ? '?' : m.name[0].toUpperCase(),
                            style: const TextStyle(
                                color: AppColors.violet,
                                fontWeight: FontWeight.w800),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text('${m.name}${m.isSelf ? ' (you)' : ''}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                      fontWeight: FontWeight.w600)),
                              Text(_roleWords(m.role),
                                  style: const TextStyle(
                                      color: AppColors.inkSoft,
                                      fontSize: 12.5)),
                            ],
                          ),
                        ),
                        Builder(builder: (_) {
                          final (label, bg, fg) = _roleLook(m.role);
                          final canChange = m.canBe.isNotEmpty;
                          final chip = Container(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 8, vertical: 3),
                            decoration: BoxDecoration(
                              color: bg,
                              borderRadius: BorderRadius.circular(8),
                            ),
                            child: Text(canChange ? '$label ▾' : label,
                                style: TextStyle(
                                    fontSize: 11.5,
                                    fontWeight: FontWeight.w700,
                                    color: fg)),
                          );
                          if (!canChange) return chip;
                          return PopupMenuButton<String>(
                            tooltip: 'Change role of ${m.name}',
                            onSelected: (role) {
                              if (role != m.role) _setRole(m, role);
                            },
                            itemBuilder: (_) => [
                              for (final role in m.canBe)
                                PopupMenuItem<String>(
                                  value: role,
                                  child: Text('${_roleLook(role).$1}: '
                                      '${_roleWords(role).toLowerCase()}'),
                                ),
                            ],
                            child: chip,
                          );
                        }),
                        if (m.canRemove)
                          IconButton(
                            tooltip: 'Remove ${m.name}',
                            onPressed: () => _remove(m),
                            icon: const Icon(Icons.person_remove_outlined,
                                size: 20, color: AppColors.inkSoft),
                          )
                        else
                          const SizedBox(width: 8),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (_readyFor != null) ...[
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: const Color(0xFFF7F3FF),
                borderRadius: BorderRadius.circular(16),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                      _emailed
                          ? 'Invite emailed to $_readyFor'
                          : 'Invite ready for $_readyFor',
                      style: const TextStyle(fontWeight: FontWeight.w700)),
                  const SizedBox(height: 4),
                  Text(
                    'They will see a Join button when they sign in with that '
                    'email. ${_emailed ? 'You can send a message as well.' : 'Send them a message so they know.'}',
                    style: const TextStyle(color: AppColors.inkSoft, fontSize: 12),
                  ),
                  const SizedBox(height: 8),
                  FilledButton.icon(
                    onPressed: () => _share(_readyFor!),
                    icon: const Icon(Icons.share_rounded, size: 18),
                    label: const Text('Send message'),
                  ),
                ],
              ),
            ),
          ],
          if (_invites.isNotEmpty) ...[
            const SizedBox(height: 12),
            _card(
              padding: const EdgeInsets.fromLTRB(16, 12, 8, 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Waiting to join · ${_invites.length}',
                      style: const TextStyle(
                          fontWeight: FontWeight.w700, fontSize: 15)),
                  for (final invite in _invites)
                    ListTile(
                      dense: true,
                      contentPadding: EdgeInsets.zero,
                      title: Text(invite['invite_email']?.toString() ?? '',
                          maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text(
                          '${_roleLook(invite['invited_role']?.toString() ?? '').$1}'
                          '${_endsIn(invite['expires_at'])}'),
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: 'Send message',
                            onPressed: () => _share(
                                invite['invite_email']?.toString() ?? ''),
                            icon: const Icon(Icons.share_rounded, size: 20),
                          ),
                          TextButton(
                            onPressed: () => _cancelInvite(invite),
                            child: const Text('Cancel'),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ],
          if (widget.canManage) ...[
          const SizedBox(height: 12),
          _card(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('Invite someone',
                    style:
                        TextStyle(fontWeight: FontWeight.w700, fontSize: 15)),
                const SizedBox(height: 10),
                TextField(
                  controller: _email,
                  keyboardType: TextInputType.emailAddress,
                  autocorrect: false,
                  decoration: const InputDecoration(
                    labelText: 'Their email',
                    prefixIcon: Icon(Icons.mail_outline_rounded),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    _roleChip('member', 'Member'),
                    _roleChip('viewer', 'Viewer'),
                    if (widget.canInviteAdmins) _roleChip('admin', 'Admin'),
                  ],
                ),
                const SizedBox(height: 4),
                const Text('Members add and edit. Viewers only look.',
                    style: TextStyle(color: AppColors.inkSoft, fontSize: 12)),
                const SizedBox(height: 12),
                SizedBox(
                  width: double.infinity,
                  height: 48,
                  child: FilledButton(
                    onPressed: _busy ? null : _invite,
                    style: FilledButton.styleFrom(
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14))),
                    child: Text(_busy ? 'Inviting…' : 'Invite'),
                  ),
                ),
              ],
            ),
          ),
          ],
          const SizedBox(height: 12),
          TextButton.icon(
            onPressed: widget.onLeave,
            style:
                TextButton.styleFrom(foregroundColor: AppColors.negative),
            icon: const Icon(Icons.logout_rounded, size: 18),
            label: const Text('Leave this workspace'),
          ),
          const SizedBox(height: 4),
          const Text(
            'Personal accounts stay private: only accounts in the Family '
            'Workspace are shared.',
            textAlign: TextAlign.center,
            style: TextStyle(color: AppColors.inkSoft, fontSize: 12),
          ),
        ],
      ),
    );
  }
}
