import '../theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:intl/intl.dart';

import '../services/report_export.dart';
import '../widgets/app_lock_settings_card.dart';
import '../widgets/settings_section.dart';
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
  });

  final Map<String, dynamic> household;
  final String role;
  final ValueChanged<Map<String, dynamic>> onHouseholdUpdated;
  final ValueChanged<String> onProfileUpdated;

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

  Future<void> _saveProfile() async {
    final user = _client.auth.currentUser;
    if (user == null) return;

    setState(() => _savingProfile = true);

    try {
      await _client.from('profiles').update({
        'display_name': _displayNameController.text.trim(),
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      }).eq('id', user.id);

      widget.onProfileUpdated(_displayNameController.text.trim());
      _message('Profile updated successfully.');
    } catch (error) {
      _message('Could not update profile: $error');
    } finally {
      if (mounted) setState(() => _savingProfile = false);
    }
  }

  Future<void> _saveHousehold() async {
    if (!_canManageHousehold) return;

    final name = _householdNameController.text.trim();
    if (name.length < 2 || name.length > 80) {
      _message('Household name must be between 2 and 80 characters.');
      return;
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
      _message('Household settings updated successfully.');
    } catch (error) {
      _message('Could not update household: $error');
    } finally {
      if (mounted) setState(() => _savingHousehold = false);
    }
  }

  void _message(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Widget _sectionCard({
    required String title,
    required String description,
    required IconData icon,
    required List<Widget> children,
  }) =>
      SettingsSection(
        title: title,
        description: description,
        icon: icon,
        children: children,
      );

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

  Widget _infoRow(IconData icon, String title, String value, {bool last = false}) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 14),
      decoration: BoxDecoration(
        border: last
            ? null
            : const Border(bottom: BorderSide(color: AppColors.outline)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 38,
            height: 38,
            decoration: BoxDecoration(
              color: AppColors.background,
              borderRadius: BorderRadius.circular(12),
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
                const SizedBox(height: 3),
                Text(value,
                    style: const TextStyle(
                        color: AppColors.inkSoft, fontSize: 13)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final user = _client.auth.currentUser;

    if (_loading) {
      return const SkeletonPage(SkeletonLayout.form);
    }

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1000),
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            const ScreenTitle(
              title: 'Settings',
              subtitle: 'Manage your profile, household and access.',
            ),
            const SizedBox(height: 22),
            _sectionCard(
              title: 'My Profile',
              description: 'Your name and email.',
              icon: Icons.person_outline,
              children: [
                TextField(
                  controller: _displayNameController,
                  decoration: const InputDecoration(
                    labelText: 'Display name',
                    hintText: 'Enter your name',
                  ),
                ),
                const SizedBox(height: 14),
                TextField(
                  readOnly: true,
                  controller: TextEditingController(text: _email ?? ''),
                  decoration: const InputDecoration(
                    labelText: 'Email address',
                  ),
                ),
                const SizedBox(height: 16),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton.icon(
                    onPressed: _savingProfile ? null : _saveProfile,
                    icon: const Icon(Icons.save_outlined),
                    label: Text(
                      _savingProfile ? 'Saving...' : 'Save profile',
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 18),
            const AppLockSettingsCard(),
            const SizedBox(height: 18),
            _sectionCard(
              title: 'Your data',
              description: 'Every entry in this workspace, as one CSV file '
                  'that opens in Excel or Google Sheets.',
              icon: Icons.download_outlined,
              children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: OutlinedButton.icon(
                    onPressed: _exporting ? null : _downloadAll,
                    icon: _exporting
                        ? const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(Icons.download_rounded),
                    label: Text(_exporting
                        ? 'Gathering entries…'
                        : 'Download all my data'),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 18),
            _sectionCard(
              title: 'Household Settings',
              description: 'The name of this workspace.',
              icon: Icons.home_work_outlined,
              children: [
                TextField(
                  controller: _householdNameController,
                  readOnly: !_canManageHousehold,
                  decoration: const InputDecoration(
                    labelText: 'Household name',
                  ),
                ),
                const SizedBox(height: 14),
                DropdownButtonFormField<String>(
                  initialValue: _currency,
                  decoration: const InputDecoration(
                    labelText: 'Currency',
                    helperText: 'Set when the workspace was created',
                  ),
                  items: _currencies.entries.map((entry) {
                    return DropdownMenuItem(
                      value: entry.key,
                      child: Text(entry.value),
                    );
                  }).toList(),
                  // Fixed when the workspace was created: every account,
                  // budget and report uses it.
                  onChanged: null,
                ),
                const SizedBox(height: 12),
                if (!_canManageHousehold)
                  Text(
                    'Only household owners and admins can change these settings.',
                    style: TextStyle(
                      color: AppColors.inkSoft,
                      fontSize: 12,
                    ),
                  ),
                const SizedBox(height: 8),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton.icon(
                    onPressed: !_canManageHousehold || _savingHousehold
                        ? null
                        : _saveHousehold,
                    icon: const Icon(Icons.save_outlined),
                    label: Text(
                      _savingHousehold ? 'Saving...' : 'Save household',
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 18),
            _sectionCard(
              title: 'Account',
              description: 'Sign-in, password and your role.',
              icon: Icons.shield_outlined,
              children: [
                if (user != null)
                  _infoRow(Icons.alternate_email, 'Signed in as',
                      user.email ?? 'Email unavailable'),
                _infoRow(Icons.groups_outlined, 'Your role here',
                    _roleLabel(widget.role),
                    last: true),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 10,
                  runSpacing: 10,
                  children: [
                    OutlinedButton.icon(
                      onPressed: () => showChangePasswordDialog(context),
                      icon: const Icon(Icons.password_rounded, size: 18),
                      label: const Text('Change password'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _confirmSignOut,
                      style: OutlinedButton.styleFrom(
                        foregroundColor: AppColors.negative,
                        side: BorderSide(
                            color: AppColors.negative.withValues(alpha: 0.4)),
                      ),
                      icon: const Icon(Icons.logout_rounded, size: 18),
                      label: const Text('Sign out'),
                    ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 22),
            Center(
              child: FutureBuilder<PackageInfo>(
                future: PackageInfo.fromPlatform(),
                builder: (context, snapshot) {
                  final info = snapshot.data;
                  return Text(
                    info == null
                        ? 'Family Finance'
                        : 'Family Finance ${info.version} '
                            '(build ${info.buildNumber})',
                    style: const TextStyle(
                        color: AppColors.inkSoft, fontSize: 12.5),
                  );
                },
              ),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}
