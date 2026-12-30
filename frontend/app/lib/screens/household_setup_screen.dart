import '../models/money_format.dart';
import '../services/invite_service.dart';
import '../services/perf_log.dart';
import '../theme/app_theme.dart';
import '../widgets/invite_cards.dart';
import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'dashboard_screen.dart';

/// Shown when an account has no workspace at all (normally every new user
/// gets a Personal Workspace when they sign up, so this is a fallback).
class HouseholdSetupScreen extends StatelessWidget {
  const HouseholdSetupScreen({super.key});

  Future<void> _open(BuildContext context, String householdId) async {
    final Map<String, dynamic> household;
    try {
      household = await Supabase.instance.client
          .from('households')
          .select('id, name, base_currency, workspace_type, created_at')
          .eq('id', householdId)
          .single();
    } catch (failure) {
      noteProblem('workspace setup: open', failure);
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('The workspace is ready, but it could not be opened. '
              'Check the connection, then close and open the app.')));
      return;
    }
    if (!context.mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(
          builder: (_) => DashboardScreen(households: [household])),
    );
  }

  @override
  Widget build(BuildContext context) {
    return GradientBackdrop(
      child: Scaffold(
        backgroundColor: Colors.transparent,
        body: SafeArea(
          child: WorkspaceSetupView(
            title: 'Welcome',
            subtitle: 'Create a Family Workspace, or join one you have been '
                'invited to.',
            onReady: (id, {required created}) => _open(context, id),
            showSignOut: true,
          ),
        ),
      ),
    );
  }
}

/// Create or join a Family Workspace, or carry on with the Personal one.
/// Used for the welcome after sign-up, from the workspace menu, and as the
/// fallback screen above.
class WorkspaceSetupView extends StatefulWidget {
  const WorkspaceSetupView({
    super.key,
    required this.title,
    required this.subtitle,
    required this.onReady,
    this.onStart,
    this.defaultCurrency = 'INR',
    this.showSignOut = false,
  });

  final String title;
  final String subtitle;

  /// Called with the workspace that was created or joined.
  final void Function(String householdId, {required bool created}) onReady;

  /// "Start using it": carry on in the Personal Workspace. Hidden when null.
  final VoidCallback? onStart;
  final String defaultCurrency;
  final bool showSignOut;

  @override
  State<WorkspaceSetupView> createState() => _WorkspaceSetupViewState();
}

class _WorkspaceSetupViewState extends State<WorkspaceSetupView> {
  final _name = TextEditingController();
  late String _currency = _currencies.contains(widget.defaultCurrency)
      ? widget.defaultCurrency
      : 'INR';
  bool _creating = false;
  bool _checking = false;
  List<WorkspaceInvite> _invites = const [];

  bool get _busy => _creating;

  String? get _myEmail => Supabase.instance.client.auth.currentUser?.email;

  @override
  void initState() {
    super.initState();
    _loadInvites();
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _message(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _create() async {
    final name = _name.text.trim();
    if (name.length < 2 || name.length > 80) {
      _message('Give the workspace a name of 2 to 80 letters.');
      return;
    }
    setState(() => _creating = true);
    try {
      final id = await Supabase.instance.client.rpc('create_household',
          params: {'p_name': name, 'p_base_currency': _currency});
      widget.onReady(id.toString(), created: true);
    } on PostgrestException catch (error) {
      _message(error.message);
    } catch (error) {
      _message('Could not create the workspace: $error');
    } finally {
      if (mounted) setState(() => _creating = false);
    }
  }

  Future<void> _loadInvites() async {
    setState(() => _checking = true);
    final invites = await InviteService().waitingForMe();
    if (!mounted) return;
    setState(() {
      _invites = invites;
      _checking = false;
    });
  }

  Widget _iconBox(IconData icon, Color background, Color color) => Container(
        width: 42,
        height: 42,
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.circular(13),
        ),
        child: Icon(icon, color: color, size: 22),
      );

  Widget _cardHead(IconData icon, Color background, Color color, String title,
          String subtitle) =>
      Row(
        children: [
          _iconBox(icon, background, color),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: const TextStyle(
                        fontWeight: FontWeight.w800, fontSize: 15.5)),
                Text(subtitle,
                    style: const TextStyle(
                        color: AppColors.inkSoft, fontSize: 12.5)),
              ],
            ),
          ),
        ],
      );

  Future<void> _pickCurrency() async {
    final picked = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (sheetContext) => SafeArea(
        child: ListView(
          shrinkWrap: true,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(20, 0, 20, 4),
              child: Text(
                'The workspace keeps this currency. It cannot be changed later.',
                style: TextStyle(color: AppColors.inkSoft, fontSize: 12.5),
              ),
            ),
            RadioGroup<String>(
              groupValue: _currency,
              onChanged: (value) => Navigator.pop(sheetContext, value),
              child: Column(
                children: [
                  for (final code in _currencies)
                    RadioListTile<String>(
                      value: code,
                      title: Text(currencyLabel(code)),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
    if (picked != null) setState(() => _currency = picked);
  }

  @override
  Widget build(BuildContext context) {
    final buttonShape =
        RoundedRectangleBorder(borderRadius: BorderRadius.circular(14));
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(20, 28, 20, 28),
          children: [
            Text(widget.title,
                style: const TextStyle(
                    fontSize: 28, fontWeight: FontWeight.w700)),
            const SizedBox(height: 4),
            Text(widget.subtitle,
                style:
                    const TextStyle(color: AppColors.inkSoft, fontSize: 14.5)),
            const SizedBox(height: 20),
            for (final invite in _invites) ...[
              InviteCard(
                key: ValueKey(invite.id),
                invite: invite,
                onJoined: (id) async => widget.onReady(id, created: false),
                onGone: _loadInvites,
              ),
              const SizedBox(height: 14),
            ],
            if (widget.onStart != null) ...[
              SoftCard(
                padding: EdgeInsets.zero,
                child: InkWell(
                  borderRadius: BorderRadius.circular(24),
                  onTap: _busy ? null : widget.onStart,
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Row(
                      children: [
                        Expanded(
                          child: _cardHead(
                            Icons.account_balance_wallet_outlined,
                            const Color(0xFFF3EEFF),
                            AppColors.violet,
                            'Start using it',
                            'Just you. You can add family later.',
                          ),
                        ),
                        const Icon(Icons.chevron_right_rounded,
                            color: AppColors.inkSoft),
                      ],
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 14),
            ],
            SoftCard(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _cardHead(
                    Icons.groups_outlined,
                    const Color(0xFFFCE7F3),
                    const Color(0xFFBE185D),
                    'Create a Family Workspace',
                    'Shared accounts, budget and goals',
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: _name,
                    enabled: !_busy,
                    maxLength: 80,
                    textCapitalization: TextCapitalization.words,
                    decoration: const InputDecoration(
                      labelText: 'Name',
                      hintText: 'e.g. Our family',
                      counterText: '',
                    ),
                  ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: _busy ? null : _pickCurrency,
                      icon: const Icon(Icons.currency_exchange_rounded,
                          size: 16),
                      label: Text('Currency: ${currencyLabel(_currency)}'),
                    ),
                  ),
                  SizedBox(
                    height: 46,
                    child: FilledButton(
                      style: FilledButton.styleFrom(shape: buttonShape),
                      onPressed: _busy ? null : _create,
                      child: Text(_creating ? 'Creating…' : 'Create and invite'),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 14),
            if (_invites.isEmpty)
              SoftCard(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    _cardHead(
                      Icons.mail_outline_rounded,
                      const Color(0xFFE0F2FE),
                      const Color(0xFF0369A1),
                      'Join your family',
                      _checking
                          ? 'Looking for invites…'
                          : 'No invite found yet',
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'Ask them to invite ${_myEmail ?? 'your email address'}. '
                      'The invite then shows here and on Home.',
                      style: const TextStyle(
                          color: AppColors.inkSoft, fontSize: 13),
                    ),
                    const SizedBox(height: 12),
                    SizedBox(
                      height: 46,
                      child: OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          shape: buttonShape,
                          backgroundColor: Colors.white,
                        ),
                        onPressed: _busy || _checking ? null : _loadInvites,
                        child: Text(_checking ? 'Checking…' : 'Check again'),
                      ),
                    ),
                  ],
                ),
              ),
            if (widget.showSignOut) ...[
              const SizedBox(height: 18),
              Center(
                child: TextButton.icon(
                  onPressed: _busy
                      ? null
                      : () => Supabase.instance.client.auth.signOut(),
                  icon: const Icon(Icons.logout_rounded, size: 18),
                  label: const Text('Sign out'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

const _currencies = ['INR', 'USD', 'EUR', 'GBP', 'AED', 'CAD', 'AUD', 'SGD'];
