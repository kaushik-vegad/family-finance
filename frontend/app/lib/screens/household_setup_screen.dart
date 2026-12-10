import '../models/money_format.dart';
import '../theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'dashboard_screen.dart';

/// Fallback setup screen for accounts that do not yet have any workspace.
/// After migration 0008, normal new users start in their Personal Workspace
/// and use the dashboard actions to create or join a Family Workspace.
class HouseholdSetupScreen extends StatefulWidget {
  const HouseholdSetupScreen({super.key});

  @override
  State<HouseholdSetupScreen> createState() => _HouseholdSetupScreenState();
}

class _HouseholdSetupScreenState extends State<HouseholdSetupScreen> {
  final _householdName = TextEditingController();
  final _inviteCode = TextEditingController();
  String _currency = 'INR';
  bool _busy = false;

  @override
  void dispose() {
    _householdName.dispose();
    _inviteCode.dispose();
    super.dispose();
  }

  Future<void> _createHousehold() async {
    if (_householdName.text.trim().length < 2) {
      _message('Enter a Family Workspace name with at least 2 characters.');
      return;
    }
    setState(() => _busy = true);
    try {
      final householdId =
          await Supabase.instance.client.rpc('create_household', params: {
        'p_name': _householdName.text.trim(),
        'p_base_currency': _currency,
      });
      final household = await Supabase.instance.client
          .from('households')
          .select('id, name, base_currency, workspace_type, created_at')
          .eq('id', householdId)
          .single();
      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(
            builder: (_) => DashboardScreen(households: [household])),
      );
    } on PostgrestException catch (error) {
      _message(error.message);
    } catch (error) {
      _message('Could not create Family Workspace: $error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _joinHousehold() async {
    final code = _inviteCode.text.trim();
    if (code.length < 32) {
      _message('Enter the complete invitation code.');
      return;
    }
    setState(() => _busy = true);
    try {
      final householdId = await Supabase.instance.client.rpc(
        'accept_household_invite',
        params: {'p_token': code},
      );
      final household = await Supabase.instance.client
          .from('households')
          .select('id, name, base_currency, workspace_type, created_at')
          .eq('id', householdId)
          .single();
      if (!mounted) return;
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(
            builder: (_) => DashboardScreen(households: [household])),
      );
    } on PostgrestException catch (error) {
      _message(error.message);
    } catch (error) {
      _message('Could not join Family Workspace: $error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _message(String message) {
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Icon(Icons.home_work_outlined,
                    color: AppColors.violet, size: 48),
                const SizedBox(height: 16),
                Text('Set up a Family Workspace',
                    textAlign: TextAlign.center,
                    style: Theme.of(context)
                        .textTheme
                        .headlineMedium
                        ?.copyWith(fontWeight: FontWeight.bold)),
                const SizedBox(height: 8),
                const Text(
                    'Create a separate Family Workspace or join one using an invitation code. Your Personal Workspace remains separate.',
                    textAlign: TextAlign.center,
                    style: TextStyle(color: AppColors.inkSoft)),
                const SizedBox(height: 28),
                LayoutBuilder(builder: (context, constraints) {
                  final create = _createCard();
                  final join = _joinCard();
                  if (constraints.maxWidth < 620) {
                    return Column(
                        children: [create, const SizedBox(height: 16), join]);
                  }
                  return Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(child: create),
                        const SizedBox(width: 16),
                        Expanded(child: join)
                      ]);
                }),
                const SizedBox(height: 16),
                TextButton.icon(
                  onPressed: _busy
                      ? null
                      : () => Supabase.instance.client.auth.signOut(),
                  icon: const Icon(Icons.logout),
                  label: const Text('Sign out'),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _createCard() => Card(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Text('Create a Family Workspace',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            const SizedBox(height: 16),
            TextField(
                controller: _householdName,
                decoration: const InputDecoration(
                    labelText: 'Family Workspace name',
                    hintText: 'e.g. Patel Family')),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              initialValue: _currency,
              decoration: const InputDecoration(labelText: 'Default currency'),
              items: _currencies
                  .map((currency) =>
                      DropdownMenuItem(
                      value: currency, child: Text(currencyLabel(currency))))
                  .toList(),
              onChanged: _busy
                  ? null
                  : (value) => setState(() => _currency = value ?? 'INR'),
            ),
            const SizedBox(height: 16),
            FilledButton(
                onPressed: _busy ? null : _createHousehold,
                child: const Text('Create Family Workspace')),
          ]),
        ),
      );

  Widget _joinCard() => Card(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const Text('Join a Family Workspace',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            const SizedBox(height: 16),
            TextField(
                controller: _inviteCode,
                decoration: const InputDecoration(
                    labelText: 'Invitation code',
                    hintText: 'Paste the code you received')),
            const SizedBox(height: 12),
            const Text(
                'The invitation must be created for the same email address you used to sign in.',
                style: TextStyle(color: AppColors.inkSoft, fontSize: 12)),
            const SizedBox(height: 16),
            OutlinedButton(
                onPressed: _busy ? null : _joinHousehold,
                child: const Text('Join Family Workspace')),
          ]),
        ),
      );
}

const _currencies = ['INR', 'USD', 'EUR', 'GBP', 'AED', 'CAD', 'AUD', 'SGD'];
