import 'package:flutter/services.dart';
import '../theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';

import '../models/app_lock.dart';
import '../services/app_lock_service.dart';
import '../services/fingerprint_service.dart';
import 'settings_section.dart';

/// Turn the app lock on or off, change the PIN and choose when it locks.
class AppLockSettingsCard extends StatefulWidget {
  const AppLockSettingsCard({super.key});

  @override
  State<AppLockSettingsCard> createState() => _AppLockSettingsCardState();
}

class _AppLockSettingsCardState extends State<AppLockSettingsCard> {
  final AppLockService _service = AppLockService.instance;
  static const _fingerprint = FingerprintService();
  bool _busy = false;
  bool _hasFingerprint = false;

  @override
  void initState() {
    super.initState();
    _service.settings.addListener(_changed);
    _fingerprint.available().then((has) {
      if (mounted) setState(() => _hasFingerprint = has);
    });
  }

  Future<void> _setFingerprint(bool on) async {
    if (on) {
      setState(() => _busy = true);
      final answer = await _fingerprint.turnOn();
      if (!mounted) return;
      setState(() => _busy = false);
      if (answer != FingerprintAnswer.ok) {
        _toast('Fingerprint unlock was not turned on.');
        return;
      }
    }
    await _run(() => _service.setFingerprint(on),
        on ? 'Fingerprint unlock is on.' : 'Fingerprint unlock is off.');
  }

  @override
  void dispose() {
    _service.settings.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _run(Future<void> Function() action, String done) async {
    setState(() => _busy = true);
    try {
      await action();
      _toast(done);
    } catch (error) {
      _toast('Could not save: $error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _turnOn() async {
    final pin = await showDialog<String>(
      context: context,
      builder: (_) => const _PinDialog(title: 'Choose a PIN', askConfirm: true),
    );
    if (pin == null) return;
    await _run(() => _service.turnOn(pin, 5), 'App lock is on.');
  }

  Future<void> _changePin() async {
    final current = _service.settings.value;
    if (current == null) return;
    final old = await showDialog<String>(
      context: context,
      builder: (_) =>
          const _PinDialog(title: 'Enter your current PIN', checkWeak: false),
    );
    if (old == null) return;
    if (!current.verify(old)) {
      _toast('That is not your current PIN.');
      return;
    }
    if (!mounted) return;
    final pin = await showDialog<String>(
      context: context,
      builder: (_) =>
          const _PinDialog(title: 'Choose a new PIN', askConfirm: true),
    );
    if (pin == null) return;
    await _run(() => _service.changePin(pin), 'PIN changed.');
  }

  Future<void> _turnOff() async {
    final current = _service.settings.value;
    if (current == null) return;
    final pin = await showDialog<String>(
      context: context,
      builder: (_) => const _PinDialog(
          title: 'Enter your PIN to turn the lock off', checkWeak: false),
    );
    if (pin == null) return;
    if (!current.verify(pin)) {
      _toast('That is not your PIN.');
      return;
    }
    await _run(_service.turnOff, 'App lock is off.');
  }

  @override
  Widget build(BuildContext context) {
    final settings = _service.settings.value;
    return SettingsSection(
      title: 'App lock',
      description: 'A PIN to open the app on this device.',
      icon: Icons.lock_outline,
      children: [
            if (settings == null)
              FilledButton.icon(
                onPressed: _busy ? null : _turnOn,
                icon: const Icon(Icons.lock_outline),
                label: const Text('Turn on app lock'),
              )
            else ...[
              InputDecorator(
                decoration: const InputDecoration(
                  labelText: 'Lock the app',
                  border: OutlineInputBorder(),
                  contentPadding:
                      EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                ),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<int>(
                    isExpanded: true,
                    value: settings.timeoutMinutes,
                    items: [
                      for (final minutes in lockTimeoutOptions)
                        DropdownMenuItem(
                          value: minutes,
                          child: Text(lockTimeoutLabel(minutes)),
                        ),
                    ],
                    onChanged: _busy
                        ? null
                        : (value) {
                            if (value == null) return;
                            _run(() => _service.setTimeout(value), 'Saved.');
                          },
                  ),
                ),
              ),
              if (_hasFingerprint) ...[
                const SizedBox(height: 12),
                Row(
                  children: [
                    const Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text('Unlock with fingerprint',
                              style: TextStyle(fontWeight: FontWeight.w600)),
                          Text(
                              'Any fingerprint set up on this phone can open '
                              'the app. The PIN keeps working.',
                              style: TextStyle(
                                  color: AppColors.inkSoft, fontSize: 12.5)),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    Switch(
                      value: _service.fingerprintOn,
                      onChanged: _busy ? null : _setFingerprint,
                    ),
                  ],
                ),
              ],
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _busy ? null : _changePin,
                      child: const Text('Change PIN'),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: OutlinedButton(
                      onPressed: _busy ? null : _turnOff,
                      child: const Text('Turn off'),
                    ),
                  ),
                ],
              ),
            ],
      ],
    );
  }
}

class _PinDialog extends StatefulWidget {
  const _PinDialog({
    required this.title,
    this.askConfirm = false,
    this.checkWeak = true,
  });

  final String title;
  final bool askConfirm;
  final bool checkWeak;

  @override
  State<_PinDialog> createState() => _PinDialogState();
}

class _PinDialogState extends State<_PinDialog> {
  final TextEditingController _pin = TextEditingController();
  final TextEditingController _again = TextEditingController();
  String? _error;

  @override
  void dispose() {
    _pin.dispose();
    _again.dispose();
    super.dispose();
  }

  void _submit() {
    final pin = _pin.text;
    if (!isValidPin(pin)) {
      setState(() => _error = 'The PIN must be 4 to 6 digits.');
      return;
    }
    if (widget.checkWeak && isWeakPin(pin)) {
      setState(() =>
          _error = 'That PIN is too easy to guess. Avoid 1111 or 1234.');
      return;
    }
    if (widget.askConfirm && _again.text != pin) {
      setState(() => _error = 'The two PINs do not match.');
      return;
    }
    Navigator.of(context).pop(pin);
  }

  Widget _field(TextEditingController controller, String label) {
    return TextField(
      controller: controller,
      obscureText: true,
      maxLength: 6,
      keyboardType: TextInputType.number,
      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
      decoration: InputDecoration(
        labelText: label,
        counterText: '',
        border: const OutlineInputBorder(),
      ),
      onSubmitted: (_) => _submit(),
    );
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: 320,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _field(_pin, 'PIN (4 to 6 digits)'),
            if (widget.askConfirm) ...[
              const SizedBox(height: 12),
              _field(_again, 'Enter it again'),
            ],
            if (_error != null) ...[
              const SizedBox(height: 10),
              Text(_error!,
                  style: const TextStyle(
                      color: AppColors.negative, fontSize: 13)),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(onPressed: _submit, child: const Text('OK')),
      ],
    );
  }
}
