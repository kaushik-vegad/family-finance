import '../models/auth_message.dart';
import '../services/auth_problem.dart';
import '../services/crash_notes.dart';
import '../services/perf_log.dart';
import '../theme/app_theme.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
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

  /// What went wrong, kept on the page until the next try.
  String? _problem;

  /// Something good to know, such as that an email is on its way.
  String? _note;

  static const _draftKey = 'sign_up_draft';

  @override
  void initState() {
    super.initState();
    _restore();
  }

  /// The name and email of a sign-up that was cut short, also when Android
  /// closed the app meanwhile. Never the password.
  Future<void> _restore() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final kept = prefs.getStringList(_draftKey);
      if (kept == null || kept.length != 2 || !mounted) return;
      if (_name.text.isNotEmpty || _email.text.isNotEmpty) return;
      setState(() {
        _register = true;
        _name.text = kept[0];
        _email.text = kept[1];
      });
    } catch (failure) {
      noteProblem('sign-up: read what was typed', failure);
    }
  }

  Future<void> _keep(List<String>? draft) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (draft == null) {
        await prefs.remove(_draftKey);
      } else {
        await prefs.setStringList(_draftKey, draft);
      }
    } catch (failure) {
      noteProblem('sign-up: keep what was typed', failure);
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || !_formKey.currentState!.validate()) return;
    final registering = _register;
    setState(() {
      _busy = true;
      _problem = null;
      _note = null;
    });
    try {
      final auth = Supabase.instance.client.auth;
      if (registering) {
        await _keep([_name.text.trim(), _email.text.trim()]);
        // An answer that comes after the wait still signs the person in.
        final response = await auth.signUp(
          email: _email.text.trim(),
          password: _password.text,
          data: {'full_name': _name.text.trim()},
        ).timeout(authWait);
        await _keep(null);
        if (!mounted || response.session != null) return;
        // The server does not say when an email is taken; it answers with an
        // account that has no way to sign in.
        final taken = response.user?.identities?.isEmpty ?? false;
        setState(() {
          _register = false;
          if (taken) {
            _problem = authMessage(
                registering: true, code: 'user_already_exists');
          } else {
            _note = 'Account created. We sent an email to '
                '${_email.text.trim()}: confirm your address there, then sign '
                'in here. It can be in the spam folder.';
          }
        });
      } else {
        await auth
            .signInWithPassword(
              email: _email.text.trim(),
              password: _password.text,
            )
            .timeout(authWait);
        await _keep(null);
      }
    } catch (error) {
      noteProblem(registering ? 'sign-up' : 'sign-in', error);
      if (mounted) {
        setState(() {
          _problem = authProblem(error, registering: registering);
          // The first try got through after all.
          if (registering &&
              error is AuthException &&
              error.code == 'user_already_exists') {
            _register = false;
          }
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _message(String text, {required bool bad}) => Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: bad ? const Color(0xFFFEE2E2) : const Color(0xFFECFDF3),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(bad ? Icons.error_outline : Icons.mark_email_read_outlined,
                  size: 20,
                  color: bad ? AppColors.negative : AppColors.positive),
              const SizedBox(width: 10),
              Expanded(
                child: Text(text,
                    style: const TextStyle(fontSize: 13.5, height: 1.4)),
              ),
            ],
          ),
        ),
      );

  /// The app closed by itself last time: say why, and let it be sent on.
  Widget _crashNote() => ValueListenableBuilder<CrashNote?>(
        valueListenable: CrashNotes.last,
        builder: (context, note, _) {
          if (note == null) return const SizedBox.shrink();
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _message(note.words, bad: true),
              Row(
                children: [
                  TextButton(
                    onPressed: () async {
                      await Clipboard.setData(ClipboardData(text: note.report));
                      if (!context.mounted) return;
                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                          content: Text('Copied. Paste it in a message to '
                              'whoever set up the app.')));
                    },
                    child: const Text('Copy details'),
                  ),
                  TextButton(
                    onPressed: () => CrashNotes.last.value = null,
                    child: const Text('Close'),
                  ),
                ],
              ),
              const SizedBox(height: 8),
            ],
          );
        },
      );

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
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Container(
                          width: 60,
                          height: 60,
                          decoration: BoxDecoration(
                            gradient: const LinearGradient(colors: [
                              Color(0xFF8B5CF6),
                              Color(0xFF38BDF8),
                            ]),
                            borderRadius: BorderRadius.circular(18),
                          ),
                          child: const Icon(
                              Icons.account_balance_wallet_rounded,
                              color: Colors.white,
                              size: 30),
                        ),
                      ),
                      const SizedBox(height: 16),
                      Text('Family Finance',
                          style: Theme.of(context)
                              .textTheme
                              .headlineMedium
                              ?.copyWith(fontWeight: FontWeight.w700)),
                      const SizedBox(height: 4),
                      const Text(
                        'Your money and your family’s, together. Personal '
                        'accounts stay private.',
                        style: TextStyle(color: AppColors.inkSoft),
                      ),
                      const SizedBox(height: 20),
                      _formCard(context),
                    ],
                  ),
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
                _crashNote(),
                SegmentedButton<bool>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: false, label: Text('Sign in')),
                    ButtonSegment(value: true, label: Text('Create account')),
                  ],
                  selected: {_register},
                  onSelectionChanged: _busy
                      ? null
                      : (value) => setState(() {
                            _register = value.first;
                            _problem = null;
                          }),
                ),
                const SizedBox(height: 18),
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
                if (_problem != null) _message(_problem!, bad: true),
                if (_note != null) _message(_note!, bad: false),
                FilledButton(
                  onPressed: _busy ? null : _submit,
                  style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 16)),
                  child: _busy ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2)) : Text(_register ? 'Create account' : 'Sign in'),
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
