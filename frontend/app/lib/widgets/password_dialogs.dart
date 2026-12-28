// Changing a password while signed in, and getting back in after forgetting
// one.
//
// Getting back in uses a code sent by email rather than a link: a link would
// have to open the app, which needs the phone set up to hand it over, while a
// code is typed straight in and works the same on a phone and on the web. The
// Reset password email in Supabase must include the code ({{ .Token }}).

import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../services/auth_problem.dart';
import '../theme/app_theme.dart';

/// The shortest password the app accepts. The server may ask for more.
const int minPasswordLength = 8;

String? _passwordProblem(String password, String repeated) {
  if (password.length < minPasswordLength) {
    return 'Use at least $minPasswordLength characters.';
  }
  if (password != repeated) return 'The two passwords are not the same.';
  return null;
}

String _authMessage(Object error) => authProblem(error, registering: false);

/// Asks for the current password and a new one, and changes it. The current
/// password is checked by signing in with it again, which also makes the
/// session fresh enough for the server to accept the change.
Future<void> showChangePasswordDialog(BuildContext context) async {
  final changed = await showDialog<bool>(
    context: context,
    builder: (_) => const _ChangePasswordDialog(),
  );
  if (changed == true && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Password changed.')),
    );
  }
}

class _ChangePasswordDialog extends StatefulWidget {
  const _ChangePasswordDialog();

  @override
  State<_ChangePasswordDialog> createState() => _ChangePasswordDialogState();
}

class _ChangePasswordDialogState extends State<_ChangePasswordDialog> {
  final _current = TextEditingController();
  final _next = TextEditingController();
  final _repeat = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _current.dispose();
    _next.dispose();
    _repeat.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final auth = Supabase.instance.client.auth;
    final email = auth.currentUser?.email;
    if (email == null) {
      setState(() => _error = 'This account has no email address.');
      return;
    }
    if (_current.text.isEmpty) {
      setState(() => _error = 'Enter your current password.');
      return;
    }
    final problem = _passwordProblem(_next.text, _repeat.text);
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      try {
        await auth.signInWithPassword(email: email, password: _current.text);
      } on AuthException catch (error) {
        // No answer says nothing about the password.
        if (error is AuthRetryableFetchException) rethrow;
        if (!mounted) return;
        setState(() {
          _busy = false;
          _error = 'Your current password is not right.';
        });
        return;
      }
      await auth.updateUser(UserAttributes(password: _next.text));
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = _authMessage(error);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      title: const Text('Change password'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _passwordField(_current, 'Current password'),
          const SizedBox(height: 12),
          _passwordField(_next, 'New password',
              helper: 'At least $minPasswordLength characters'),
          const SizedBox(height: 12),
          _passwordField(_repeat, 'New password again',
              onSubmitted: (_) => _save()),
          if (_error != null) DialogErrorText(_error!),
        ],
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _busy ? null : _save,
          child: Text(_busy ? 'Changing…' : 'Change password'),
        ),
      ],
    );
  }
}

/// Sends a code to the person's email, then takes the code and a new
/// password, and signs them in with it.
Future<void> showForgotPasswordDialog(BuildContext context,
    {String email = ''}) async {
  final done = await showDialog<bool>(
    context: context,
    barrierDismissible: false,
    builder: (_) => _ForgotPasswordDialog(email: email),
  );
  if (done == true && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Password changed. You are signed in.')),
    );
  }
}

class _ForgotPasswordDialog extends StatefulWidget {
  const _ForgotPasswordDialog({required this.email});

  final String email;

  @override
  State<_ForgotPasswordDialog> createState() => _ForgotPasswordDialogState();
}

class _ForgotPasswordDialogState extends State<_ForgotPasswordDialog> {
  late final _email = TextEditingController(text: widget.email);
  final _code = TextEditingController();
  final _next = TextEditingController();
  final _repeat = TextEditingController();

  /// False while asking for the email; true once the code has been sent.
  bool _codeSent = false;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _email.dispose();
    _code.dispose();
    _next.dispose();
    _repeat.dispose();
    super.dispose();
  }

  Future<void> _sendCode() async {
    final email = _email.text.trim();
    if (!email.contains('@')) {
      setState(() => _error = 'Enter the email address you sign in with.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await Supabase.instance.client.auth.resetPasswordForEmail(email);
      if (!mounted) return;
      setState(() {
        _busy = false;
        _codeSent = true;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = _authMessage(error);
      });
    }
  }

  Future<void> _reset() async {
    final code = _code.text.replaceAll(RegExp(r'\s'), '');
    if (!RegExp(r'^\d{6,10}$').hasMatch(code)) {
      setState(() => _error = 'Enter the code from the email.');
      return;
    }
    final problem = _passwordProblem(_next.text, _repeat.text);
    if (problem != null) {
      setState(() => _error = problem);
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    final auth = Supabase.instance.client.auth;
    try {
      await auth.verifyOTP(
        email: _email.text.trim(),
        token: code,
        type: OtpType.recovery,
      );
      await auth.updateUser(UserAttributes(password: _next.text));
      if (mounted) Navigator.pop(context, true);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = error is AuthException &&
                error is! AuthRetryableFetchException
            ? 'That code did not work. It may be mistyped or too old: '
                'send a new one and try again.'
            : _authMessage(error);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      scrollable: true,
      title: const Text('Reset your password'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            _codeSent
                ? 'We have emailed a code to ${_email.text.trim()}. Enter it '
                    'with your new password.'
                : 'Enter your email and we will send you a code to set a new '
                    'password.',
            style: const TextStyle(color: AppColors.inkSoft, fontSize: 13.5),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _email,
            enabled: !_codeSent,
            keyboardType: TextInputType.emailAddress,
            autofillHints: const [AutofillHints.email],
            decoration: const InputDecoration(labelText: 'Email'),
            onSubmitted: (_) => _codeSent ? null : _sendCode(),
          ),
          if (_codeSent) ...[
            const SizedBox(height: 12),
            TextField(
              controller: _code,
              keyboardType: TextInputType.number,
              autofillHints: const [AutofillHints.oneTimeCode],
              decoration: const InputDecoration(labelText: 'Code from email'),
            ),
            const SizedBox(height: 12),
            _passwordField(_next, 'New password',
                helper: 'At least $minPasswordLength characters'),
            const SizedBox(height: 12),
            _passwordField(_repeat, 'New password again',
                onSubmitted: (_) => _reset()),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: _busy ? null : _sendCode,
                child: const Text('Send a new code'),
              ),
            ),
          ],
          if (_error != null) DialogErrorText(_error!),
        ],
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context, false),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _busy ? null : (_codeSent ? _reset : _sendCode),
          child: Text(_busy
              ? 'Please wait…'
              : _codeSent
                  ? 'Set new password'
                  : 'Send code'),
        ),
      ],
    );
  }
}

Widget _passwordField(
  TextEditingController controller,
  String label, {
  String? helper,
  ValueChanged<String>? onSubmitted,
}) =>
    TextField(
      controller: controller,
      obscureText: true,
      autocorrect: false,
      enableSuggestions: false,
      decoration: InputDecoration(labelText: label, helperText: helper),
      onSubmitted: onSubmitted,
    );
