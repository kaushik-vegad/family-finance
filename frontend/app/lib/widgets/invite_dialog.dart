import 'package:material_ui/material_ui.dart';

class InviteInput {
  const InviteInput({required this.email, required this.role});
  final String email, role;
}

class InviteDialog extends StatefulWidget {
  const InviteDialog({super.key});
  @override
  State<InviteDialog> createState() => _InviteDialogState();
}

class _InviteDialogState extends State<InviteDialog> {
  final _email = TextEditingController();
  String _role = 'member';
  String? _error;
  @override
  void dispose() {
    _email.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Invite a household member'),
        content: Column(mainAxisSize: MainAxisSize.min, children: [
          TextField(
              controller: _email,
              keyboardType: TextInputType.emailAddress,
              autocorrect: false,
              decoration: InputDecoration(
                  labelText: 'Their email', errorText: _error)),
          const SizedBox(height: 12),
          DropdownButtonFormField<String>(
              initialValue: _role,
              decoration: const InputDecoration(labelText: 'Role'),
              items: const [
                DropdownMenuItem(
                    value: 'member', child: Text('Member – add transactions')),
                DropdownMenuItem(
                    value: 'viewer',
                    child: Text('Viewer – view permitted records')),
                DropdownMenuItem(
                    value: 'admin', child: Text('Admin – manage household'))
              ],
              onChanged: (value) => setState(() => _role = value ?? 'member')),
        ]),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () {
                final email = _email.text.trim().toLowerCase();
                if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email)) {
                  setState(() =>
                      _error = 'Enter the email they sign in with.');
                  return;
                }
                Navigator.pop(context, InviteInput(email: email, role: _role));
              },
              child: const Text('Invite'))
        ],
      );
}
