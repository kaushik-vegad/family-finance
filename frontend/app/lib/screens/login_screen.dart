import '../theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../widgets/password_dialogs.dart';

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _formKey = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _register = false;
  bool _busy = false;
  bool _hidePassword = true;

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _busy = true);
    try {
      final auth = Supabase.instance.client.auth;
      if (_register) {
        final response = await auth.signUp(
          email: _email.text.trim(),
          password: _password.text,
          data: {'full_name': _name.text.trim()},
        );
        if (!mounted) return;
        if (response.session == null) {
          _show('Account created. Check your email to confirm your address, then sign in.');
          setState(() => _register = false);
        }
      } else {
        await auth.signInWithPassword(
          email: _email.text.trim(),
          password: _password.text,
        );
      }
    } on AuthException catch (error) {
      if (mounted) _show(error.message);
    } catch (error) {
      if (mounted) _show('Something went wrong: $error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _show(String message) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    final isWide = MediaQuery.sizeOf(context).width > 760;
    return GradientBackdrop(
        child: Scaffold(
      backgroundColor: Colors.transparent,
      body: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 980),
            child: isWide
                ? Row(
                    children: [
                      Expanded(child: _intro(context)),
                      const SizedBox(width: 42),
                      Expanded(child: _formCard(context)),
                    ],
                  )
                : _formCard(context),
          ),
        ),
      ),
    ));
  }

  Widget _intro(BuildContext context) => Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.account_balance_wallet_rounded, size: 54, color: AppColors.violetSoft),
            const SizedBox(height: 24),
            Text('Your money,\nyour family,\none clear picture.', style: Theme.of(context).textTheme.headlineLarge?.copyWith(fontWeight: FontWeight.w600, height: 1.1)),
            const SizedBox(height: 16),
            const Text('Keep personal accounts private while managing shared household finances together.'),
            const SizedBox(height: 28),
            const _Feature(icon: Icons.lock_outline, text: 'Private household workspaces'),
            const _Feature(icon: Icons.people_outline, text: 'Personal and shared accounts'),
            const _Feature(icon: Icons.insights_outlined, text: 'Simple income and expense tracking'),
          ],
        ),
      );

  Widget _formCard(BuildContext context) => Card(
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Form(
            key: _formKey,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(_register ? 'Create your account' : 'Welcome back', style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold)),
                const SizedBox(height: 8),
                Text(_register ? 'Start your private finance workspace.' : 'Sign in to view your household finances.', style: const TextStyle(color: AppColors.inkSoft)),
                const SizedBox(height: 24),
                if (_register) ...[
                  TextFormField(
                    controller: _name,
                    decoration: const InputDecoration(labelText: 'Full name', prefixIcon: Icon(Icons.person_outline)),
                    validator: (value) => (value == null || value.trim().isEmpty) ? 'Enter your name' : null,
                  ),
                  const SizedBox(height: 14),
                ],
                TextFormField(
                  controller: _email,
                  keyboardType: TextInputType.emailAddress,
                  decoration: const InputDecoration(labelText: 'Email address', prefixIcon: Icon(Icons.email_outlined)),
                  validator: (value) => (value == null || !value.contains('@')) ? 'Enter a valid email address' : null,
                ),
                const SizedBox(height: 14),
                TextFormField(
                  controller: _password,
                  obscureText: _hidePassword,
                  decoration: InputDecoration(
                    labelText: 'Password',
                    prefixIcon: const Icon(Icons.lock_outline),
                    suffixIcon: IconButton(
                      onPressed: () => setState(() => _hidePassword = !_hidePassword),
                      icon: Icon(_hidePassword ? Icons.visibility_outlined : Icons.visibility_off_outlined),
                    ),
                  ),
                  validator: (value) => (value == null || value.length < 8) ? 'Use at least 8 characters' : null,
                ),
                if (!_register)
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      onPressed: _busy
                          ? null
                          : () => showForgotPasswordDialog(context,
                              email: _email.text.trim()),
                      child: const Text('Forgot password?'),
                    ),
                  ),
                SizedBox(height: _register ? 22 : 8),
                FilledButton(
                  onPressed: _busy ? null : _submit,
                  style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 16)),
                  child: _busy ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2)) : Text(_register ? 'Create account' : 'Sign in'),
                ),
                const SizedBox(height: 12),
                TextButton(
                  onPressed: _busy ? null : () => setState(() => _register = !_register),
                  child: Text(_register ? 'Already registered? Sign in' : 'New here? Create an account'),
                ),
              ],
            ),
          ),
        ),
      );
}

class _Feature extends StatelessWidget {
  const _Feature({required this.icon, required this.text});
  final IconData icon;
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: Row(children: [Icon(icon, color: AppColors.violet), const SizedBox(width: 12), Text(text)]),
      );
}
