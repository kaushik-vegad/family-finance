import 'package:flutter/services.dart';
import '../theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/app_lock.dart';
import '../services/app_lock_service.dart';
import '../services/perf_log.dart';

/// Covers the app with a PIN screen when the app lock is on: when the app is
/// opened, and when you come back after the chosen time away. The app
/// underneath keeps its place and state.
class AppLockGate extends StatefulWidget {
  const AppLockGate({super.key, required this.child});

  final Widget child;

  @override
  State<AppLockGate> createState() => _AppLockGateState();
}

class _AppLockGateState extends State<AppLockGate>
    with WidgetsBindingObserver {
  final AppLockService _service = AppLockService.instance;
  bool _locked = false;
  DateTime? _leftAt;

  /// Until the first unlock, settings arriving late must still lock the app:
  /// reload() reads them after this widget is built, so a cold start could
  /// otherwise slip through without asking.
  bool _unlockedOnce = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    mark('lock: reading the PIN setting');
    _service.reload();
    _locked = _service.settings.value != null;
    _service.settings.addListener(_onSettings);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _service.settings.removeListener(_onSettings);
    super.dispose();
  }

  void _onSettings() {
    if (!mounted) return;
    // Turning the lock off removes any lock screen. Turning it on does not
    // lock you out of the screen you are on.
    if (_service.settings.value == null && _locked) {
      setState(() => _locked = false);
      return;
    }
    // Settings read after start-up: lock now, since this is still the cold
    // start the person has not unlocked yet.
    if (_service.settings.value != null && !_locked && !_unlockedOnce) {
      setState(() => _locked = true);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final settings = _service.settings.value;
    if (settings == null) return;
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      // The camera, the gallery and the file picker all pause us. Coming back
      // from one of those is not leaving the app.
      if (_service.inOwnPicker) return;
      _leftAt ??= DateTime.now();
    } else if (state == AppLifecycleState.resumed) {
      if (_service.inOwnPicker) {
        _leftAt = null;
        return;
      }
      final lock = shouldLock(
        leftAt: _leftAt,
        now: DateTime.now(),
        timeoutMinutes: settings.timeoutMinutes,
      );
      _leftAt = null;
      if (lock && !_locked) setState(() => _locked = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = _service.settings.value;
    return Stack(
      children: [
        Positioned.fill(child: widget.child),
        if (_locked && settings != null)
          Positioned.fill(
            child: LockScreen(
              settings: settings,
              onUnlocked: () => setState(() {
                _locked = false;
                _unlockedOnce = true;
              }),
            ),
          ),
      ],
    );
  }
}

/// The PIN prompt.
class LockScreen extends StatefulWidget {
  const LockScreen({
    super.key,
    required this.settings,
    required this.onUnlocked,
  });

  final AppLockSettings settings;
  final VoidCallback onUnlocked;

  @override
  State<LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends State<LockScreen> {
  final TextEditingController _pin = TextEditingController();
  int _failed = 0;
  String? _message;
  bool _checking = false;

  @override
  void dispose() {
    _pin.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_checking) return;
    final pin = _pin.text;
    if (!isValidPin(pin)) {
      setState(() => _message = 'Enter your 4 to 6 digit PIN.');
      return;
    }
    setState(() => _checking = true);
    // Let the spinner paint before the (deliberately slow) hash runs.
    await Future<void>.delayed(const Duration(milliseconds: 30));
    final ok = widget.settings.verify(pin);
    if (!mounted) return;
    if (ok) {
      widget.onUnlocked();
      return;
    }
    _failed++;
    _pin.clear();
    if (_failed >= maxPinAttempts) {
      await Supabase.instance.client.auth.signOut();
      return;
    }
    setState(() {
      _checking = false;
      _message = 'Wrong PIN. ${maxPinAttempts - _failed} '
          '${maxPinAttempts - _failed == 1 ? 'try' : 'tries'} left before you '
          'are signed out.';
    });
  }

  @override
  Widget build(BuildContext context) {
    return GradientBackdrop(
      child: Material(
        color: Colors.transparent,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 360),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: SoftCard(
                padding: const EdgeInsets.all(24),
                child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.lock_outline,
                    size: 44, color: AppColors.violet),
                const SizedBox(height: 12),
                const Text('Family Finance is locked',
                    style:
                        TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
                const SizedBox(height: 4),
                Text('Enter your PIN to continue.',
                    style: TextStyle(color: AppColors.inkSoft)),
                const SizedBox(height: 20),
                TextField(
                  controller: _pin,
                  autofocus: true,
                  obscureText: true,
                  maxLength: 6,
                  textAlign: TextAlign.center,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  style: const TextStyle(fontSize: 22, letterSpacing: 8),
                  decoration: const InputDecoration(
                    counterText: '',
                    hintText: 'PIN',
                    border: OutlineInputBorder(),
                  ),
                  onSubmitted: (_) => _submit(),
                ),
                if (_message != null) ...[
                  const SizedBox(height: 8),
                  Text(_message!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                          color: AppColors.negative, fontSize: 13)),
                ],
                const SizedBox(height: 16),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton(
                    onPressed: _checking ? null : _submit,
                    child: Text(_checking ? 'Checking...' : 'Unlock'),
                  ),
                ),
                const SizedBox(height: 8),
                TextButton(
                  onPressed: () => Supabase.instance.client.auth.signOut(),
                  child: const Text('Forgot PIN? Sign out'),
                ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
  }
}
