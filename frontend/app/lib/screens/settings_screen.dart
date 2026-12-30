import '../theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:intl/intl.dart';

import '../services/report_export.dart';
import '../widgets/app_lock_settings_card.dart';
import '../services/app_lock_service.dart';
import '../widgets/skeleton.dart';
import 'package:package_info_plus/package_info_plus.dart';
import '../widgets/password_dialogs.dart';

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.household,
    required this.role,
    required this.onHouseholdUpdated,
    required this.onProfileUpdated,
    this.onOpenMembers,
    this.onOpenNotifications,
    this.onOpenBudget,
    this.onSpeedCheck,
  });

  final Map<String, dynamic> household;
  final String role;
  final ValueChanged<Map<String, dynamic>> onHouseholdUpdated;
  final ValueChanged<String> onProfileUpdated;

  /// Rows that open other parts of the app. A row is hidden when its
  /// callback is not given.
  final Future<void> Function()? onOpenMembers;
  final VoidCallback? onOpenNotifications;
  final VoidCallback? onOpenBudget;
  final Future<void> Function()? onSpeedCheck;

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  bool _exporting = false;

  /// Every entry in the workspace, oldest first, with account names.
  Future<void> _downloadAll() async {
    final client = Supabase.instance.client;
    final householdId = widget.household['id'].toString();
    setState(() => _exporting = true);
    try {
      final accounts = await client
          .from('accounts')
          .select('id, name')
          .eq('household_id', householdId);
      final names = {
        for (final a in accounts) a['id'].toString(): a['name']?.toString() ?? '',
      };
      const pageSize = 1000;
      final rows = <Map<String, dynamic>>[];
      for (var offset = 0;; offset += pageSize) {
        final page = await client
            .from('transactions')
            .select('id, transaction_date, transaction_type, category_name, '
                'description, account_id, transfer_account_id, amount_minor, '
                'currency_code, reversal_of_id')
            .eq('household_id', householdId)
            .order('transaction_date')
            .order('id')
            .range(offset, offset + pageSize - 1);
        rows.addAll(List<Map<String, dynamic>>.from(page));
        if (page.length < pageSize) break;
      }
      final reversed = {
        for (final r in rows)
          if (r['reversal_of_id'] != null) r['reversal_of_id'].toString(),
      };
      final table = <List<Object?>>[
        ['Date', 'Type', 'Status', 'Category', 'Description', 'From account',
          'To account', 'Amount', 'Currency'],
        for (final r in rows)
          [
            r['transaction_date'],
            r['transaction_type'],
            r['reversal_of_id'] != null
                ? 'Reversal'
                : reversed.contains(r['id']?.toString())
                    ? 'Reversed'
                    : 'Active',
            r['category_name'],
            r['description'],
            names[r['account_id']?.toString()] ?? '',
            names[r['transfer_account_id']?.toString()] ?? '',
            (((r['amount_minor'] as num?)?.toInt() ?? 0) / 100)
                .toStringAsFixed(2),
            r['currency_code'],
          ],
      ];
      final ok = await saveExport(
        name: 'Family Finance all entries '
            '${DateFormat('d MMM yyyy').format(DateTime.now())}',
        bytes: csvBytes(table),
        extension: 'csv',
        mime: 'text/csv',
      );
      if (ok && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Saved ${rows.length} entries.')));
      }
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Could not download: $error')));
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  final _client = Supabase.instance.client;
  final _displayNameController = TextEditingController();
  final _householdNameController = TextEditingController();

  String? _email;
  String _currency = 'INR';
  bool _loading = true;
  bool _savingProfile = false;
  bool _savingHousehold = false;

  bool get _canManageHousehold =>
      widget.role == 'owner' || widget.role == 'admin';

  static const _currencies = {
    'INR': 'Indian Rupee (₹ INR)',
    'USD': r'US Dollar ($ USD)',
    'EUR': 'Euro (€ EUR)',
    'GBP': 'British Pound (£ GBP)',
    'AED': 'UAE Dirham (AED)',
    'CAD': 'Canadian Dollar (CAD)',
    'AUD': 'Australian Dollar (AUD)',
    'SGD': 'Singapore Dollar (SGD)',
  };

  @override
  void initState() {
    super.initState();
    _householdNameController.text = widget.household['name']?.toString() ?? '';
    _currency = widget.household['base_currency']?.toString() ?? 'INR';
    _loadProfile();
  }

  @override
  void dispose() {
    _displayNameController.dispose();
    _householdNameController.dispose();
    super.dispose();
  }

  Future<void> _loadProfile() async {
    try {
      final user = _client.auth.currentUser;
      if (user == null) return;

      final profile = await _client
          .from('profiles')
          .select('display_name')
          .eq('id', user.id)
          .maybeSingle();

      if (!mounted) return;

      _displayNameController.text = profile?['display_name']?.toString() ?? '';
      _email = user.email;
    } catch (error) {
      _message('Could not load profile: $error');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<bool> _saveProfile() async {
    final user = _client.auth.currentUser;
    if (user == null) return false;

    setState(() => _savingProfile = true);

    try {
      await _client.from('profiles').update({
        'display_name': _displayNameController.text.trim(),
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      }).eq('id', user.id);

      widget.onProfileUpdated(_displayNameController.text.trim());
      _message('Your name is saved.');
      return true;
    } catch (error) {
      _message('Could not update profile: $error');
      return false;
    } finally {
      if (mounted) setState(() => _savingProfile = false);
    }
  }

  Future<bool> _saveHousehold() async {
    if (!_canManageHousehold) return false;

    final name = _householdNameController.text.trim();
    if (name.length < 2 || name.length > 80) {
      _message('The name must be between 2 and 80 characters.');
      return false;
    }

    setState(() => _savingHousehold = true);

    try {
      final householdId = widget.household['id'] as String;

      await _client.from('households').update({
        'name': name,
        'base_currency': _currency,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      }).eq('id', householdId);

      final updatedHousehold = {
        ...widget.household,
        'name': name,
        'base_currency': _currency,
      };

      widget.onHouseholdUpdated(updatedHousehold);
      _message('Workspace name is saved.');
      return true;
    } catch (error) {
      _message('Could not update workspace: $error');
      return false;
    } finally {
      if (mounted) setState(() => _savingHousehold = false);
    }
  }

  void _message(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  static String _roleLabel(String role) => switch (role) {
        'owner' => 'Owner',
        'admin' => 'Admin',
        'member' => 'Member',
        'viewer' => 'Viewer (read only)',
        _ => role,
      };

  Future<void> _confirmSignOut() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Sign out?'),
        content: const Text(
            'You will need your email and password to sign in again. Your '
            'data stays safe in your account.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Sign out'),
          ),
        ],
      ),
    );
    if (yes == true) await Supabase.instance.client.auth.signOut();
  }


  /// A page on top of Settings, with a back arrow.
  Future<void> _openPage(String title, Widget Function(BuildContext) body) =>
      Navigator.of(context).push<void>(MaterialPageRoute<void>(
        builder: (pageContext) => GradientBackdrop(
          child: Scaffold(
            backgroundColor: Colors.transparent,
            appBar: AppBar(
              backgroundColor: Colors.transparent,
              title: Text(title),
            ),
            body: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 640),
                child: body(pageContext),
              ),
            ),
          ),
        ),
      ));

  Future<void> _openProfile() async {
    await _openPage(
      'You',
      (pageContext) => StatefulBuilder(
        builder: (pageContext, setPage) => ListView(
          padding: const EdgeInsets.all(20),
          children: [
            SoftCard(
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: _displayNameController,
                    textCapitalization: TextCapitalization.words,
                    decoration: const InputDecoration(
                      labelText: 'Your name',
                      hintText: 'What family members see',
                    ),
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    readOnly: true,
                    controller: TextEditingController(text: _email ?? ''),
                    decoration: const InputDecoration(
                      labelText: 'Email',
                      helperText: 'You sign in with this. It cannot be changed here.',
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 18),
            SizedBox(
              height: 50,
              child: FilledButton(
                onPressed: _savingProfile
                    ? null
                    : () async {
                        setPage(() {});
                        final ok = await _saveProfile();
                        if (ok && pageContext.mounted) {
                          Navigator.of(pageContext).pop();
                        } else if (pageContext.mounted) {
                          setPage(() {});
                        }
                      },
                child: Text(_savingProfile ? 'Saving…' : 'Save'),
              ),
            ),
          ],
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  Future<void> _openWorkspace() async {
    await _openPage(
      'Workspace',
      (pageContext) => StatefulBuilder(
        builder: (pageContext, setPage) => ListView(
          padding: const EdgeInsets.all(20),
          children: [
            SoftCard(
              padding: const EdgeInsets.all(18),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  TextField(
                    controller: _householdNameController,
                    readOnly: !_canManageHousehold,
                    textCapitalization: TextCapitalization.words,
                    decoration: const InputDecoration(labelText: 'Name'),
                  ),
                  const SizedBox(height: 14),
                  InputDecorator(
                    decoration: const InputDecoration(
                      labelText: 'Currency',
                      helperText: 'Set when the workspace was created. Every '
                          'account, budget and report uses it.',
                    ),
                    child: Text(_currencies[_currency] ?? _currency),
                  ),
                  const SizedBox(height: 14),
                  InputDecorator(
                    decoration: const InputDecoration(labelText: 'Your role'),
                    child: Text(_roleLabel(widget.role)),
                  ),
                  if (!_canManageHousehold) ...[
                    const SizedBox(height: 12),
                    const Text(
                      'Only owners and admins can rename the workspace.',
                      style: TextStyle(color: AppColors.inkSoft, fontSize: 12.5),
                    ),
                  ],
                ],
              ),
            ),
            if (widget.onOpenMembers != null) ...[
              const SizedBox(height: 14),
              SoftCard(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
                child: _row(
                  Icons.group_outlined,
                  'Members',
                  'Who shares this workspace',
                  onTap: () => widget.onOpenMembers!(),
                  last: true,
                ),
              ),
            ],
            if (_canManageHousehold) ...[
              const SizedBox(height: 18),
              SizedBox(
                height: 50,
                child: FilledButton(
                  onPressed: _savingHousehold
                      ? null
                      : () async {
                          setPage(() {});
                          final ok = await _saveHousehold();
                          if (ok && pageContext.mounted) {
                            Navigator.of(pageContext).pop();
                          } else if (pageContext.mounted) {
                            setPage(() {});
                          }
                        },
                  child: Text(_savingHousehold ? 'Saving…' : 'Save'),
                ),
              ),
            ],
          ],
        ),
      ),
    );
    if (mounted) setState(() {});
  }

  Future<void> _openAppLock() => _openPage(
        'App lock',
        (_) => ListView(
          padding: const EdgeInsets.all(20),
          children: const [AppLockSettingsCard()],
        ),
      );

  /// One row in a settings group: icon, title, a short line, and what is on
  /// the right (a chevron unless something else is given).
  Widget _row(
    IconData icon,
    String title,
    String subtitle, {
    VoidCallback? onTap,
    Widget? trailing,
    bool last = false,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 12),
        decoration: BoxDecoration(
          border: last
              ? null
              : Border(
                  bottom: BorderSide(
                    color: AppColors.outline.withValues(alpha: 0.9),
                  ),
                ),
        ),
        child: Row(
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: const Color(0xFFF3EEFF),
                borderRadius: BorderRadius.circular(11),
              ),
              child: Icon(icon, size: 19, color: AppColors.violet),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: const TextStyle(
                          fontWeight: FontWeight.w600, fontSize: 15)),
                  const SizedBox(height: 2),
                  Text(subtitle,
                      style: const TextStyle(
                          color: AppColors.inkSoft, fontSize: 12.5)),
                ],
              ),
            ),
            trailing ??
                const Icon(Icons.chevron_right_rounded,
                    color: AppColors.inkSoft),
          ],
        ),
      ),
    );
  }

  /// A titled group of rows.
  Widget _group(String title, List<Widget> rows) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 0, 6, 8),
          child: Text(title,
              style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 15)),
        ),
        SoftCard(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 4),
          child: Column(children: rows),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const SkeletonPage(SkeletonLayout.form);
    }

    final name = _displayNameController.text.trim();
    final initial = (name.isNotEmpty ? name : (_email ?? '?'))
        .substring(0, 1)
        .toUpperCase();
    final workspaceName = widget.household['name']?.toString() ?? 'Workspace';

    final workspaceItems = <(IconData, String, String, VoidCallback)>[
      (Icons.home_work_outlined, 'Workspace', '$workspaceName · $_currency',
          _openWorkspace),
      if (widget.onOpenMembers != null)
        (Icons.group_outlined, 'Members', 'Who shares this workspace',
            () => widget.onOpenMembers!()),
      if (widget.onOpenNotifications != null)
        (Icons.notifications_none_rounded, 'Notifications',
            'EMIs, bills, budget alerts', widget.onOpenNotifications!),
      if (widget.onOpenBudget != null)
        (Icons.pie_chart_outline_rounded, 'Budget',
            'Monthly limits by category', widget.onOpenBudget!),
    ];

    final appRows = <Widget>[
      if (widget.onSpeedCheck != null)
        _row(Icons.speed_rounded, 'Speed check', 'How fast the app loads',
            onTap: () => widget.onSpeedCheck!()),
      FutureBuilder<PackageInfo>(
        future: PackageInfo.fromPlatform(),
        builder: (context, snapshot) {
          final info = snapshot.data;
          return _row(
            Icons.info_outline_rounded,
            'About',
            info == null
                ? 'Family Finance'
                : 'Family Finance ${info.version} (build ${info.buildNumber})',
            trailing: const SizedBox.shrink(),
            last: true,
          );
        },
      ),
    ];

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            const ScreenTitle(
              title: 'Settings',
              subtitle: 'You, this workspace and the app.',
            ),
            const SizedBox(height: 18),
            SoftCard(
              padding: const EdgeInsets.all(16),
              child: InkWell(
                onTap: _openProfile,
                child: Row(
                  children: [
                    Container(
                      width: 52,
                      height: 52,
                      alignment: Alignment.center,
                      decoration: const BoxDecoration(
                        shape: BoxShape.circle,
                        gradient: LinearGradient(
                          colors: [Color(0xFF8B5CF6), Color(0xFF38BDF8)],
                        ),
                      ),
                      child: Text(initial,
                          style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w800,
                              fontSize: 20)),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(name.isEmpty ? 'Add your name' : name,
                              style: const TextStyle(
                                  fontWeight: FontWeight.w800, fontSize: 16)),
                          Text(_email ?? '',
                              style: const TextStyle(
                                  color: AppColors.inkSoft, fontSize: 12.5)),
                        ],
                      ),
                    ),
                    TextButton(
                        style: TextButton.styleFrom(
                          minimumSize: const Size(48, 42),
                          tapTargetSize: MaterialTapTargetSize.padded,
                        ),
                        onPressed: _openProfile,
                        child: const Text('Edit')),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 20),
            _group('This workspace', [
              for (final (i, (icon, title, subtitle, onTap))
                  in workspaceItems.indexed)
                _row(icon, title, subtitle,
                    onTap: onTap, last: i == workspaceItems.length - 1),
            ]),
            const SizedBox(height: 20),
            _group('Security & data', [
              ValueListenableBuilder(
                valueListenable: AppLockService.instance.settings,
                builder: (context, lock, _) => _row(
                  Icons.lock_outline_rounded,
                  'App lock',
                  lock == null ? 'Off' : 'PIN is on',
                  onTap: _openAppLock,
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(lock == null ? 'Off' : 'On',
                          style: TextStyle(
                              fontWeight: FontWeight.w700,
                              color: lock == null
                                  ? AppColors.inkSoft
                                  : AppColors.violet)),
                      const Icon(Icons.chevron_right_rounded,
                          color: AppColors.inkSoft),
                    ],
                  ),
                ),
              ),
              _row(Icons.password_rounded, 'Password', 'Change it',
                  onTap: () => showChangePasswordDialog(context)),
              _row(
                Icons.download_outlined,
                'Download all my data',
                _exporting ? 'Gathering entries…' : 'CSV of every entry',
                onTap: _exporting ? null : _downloadAll,
                trailing: _exporting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(strokeWidth: 2))
                    : null,
                last: true,
              ),
            ]),
            const SizedBox(height: 20),
            _group('App', appRows),
            const SizedBox(height: 22),
            SizedBox(
              height: 50,
              child: OutlinedButton.icon(
                onPressed: _confirmSignOut,
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppColors.negative,
                  backgroundColor: Colors.white,
                  side: const BorderSide(color: AppColors.outline),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14)),
                ),
                icon: const Icon(Icons.logout_rounded, size: 18),
                label: const Text('Sign out',
                    style: TextStyle(fontWeight: FontWeight.w700)),
              ),
            ),
            const SizedBox(height: 12),
          ],
        ),
      ),
    );
  }
}
