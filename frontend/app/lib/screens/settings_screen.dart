import '../theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../widgets/app_lock_settings_card.dart';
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
  }) {
    return SoftCard(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: AppColors.background,
                  borderRadius: BorderRadius.circular(13),
                ),
                child: Icon(icon, color: AppColors.violet, size: 21),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            description,
            style: const TextStyle(color: AppColors.inkSoft, fontSize: 13),
          ),
          const SizedBox(height: 20),
          ...children,
        ],
      ),
    );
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
              description: 'Your personal account information.',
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
              title: 'Household Settings',
              description: 'Manage your shared finance workspace.',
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
                    labelText: 'Base currency',
                  ),
                  items: _currencies.entries.map((entry) {
                    return DropdownMenuItem(
                      value: entry.key,
                      child: Text(entry.value),
                    );
                  }).toList(),
                  onChanged: !_canManageHousehold
                      ? null
                      : (value) {
                          if (value != null) {
                            setState(() => _currency = value);
                          }
                        },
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
              description: 'Who is signed in, and what they can do here.',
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
