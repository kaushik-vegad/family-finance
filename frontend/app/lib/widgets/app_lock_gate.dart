import 'dart:async';

import 'package:flutter/services.dart';
import '../theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../models/app_lock.dart';
import '../services/app_lock_service.dart';
import '../services/fingerprint_service.dart';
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

  StreamSubscription<AuthState>? _auth;

  /// Whether someone was signed in already (so a "signed in" event is not
  /// a fresh sign-in with the password).
  bool _hadSession = Supabase.instance.client.auth.currentSession != null;

  /// Signing in, out, or the account changing: read the PIN settings again.
  /// A sign-in with the password just now needs no PIN on top.
  void _onAuth(AuthState state) {
    if (!mounted) return;
    switch (state.event) {
      case AuthChangeEvent.signedIn:
        // Only a real sign-in from the sign-in page, not a session that was
        // already there being reported again.
        if (!_hadSession) {
          _unlockedOnce = true;
          _leftAt = null;
          // The password was right, so the PIN tries start again.
          unawaited(_service.saveFailedAttempts(0));
          if (_locked) setState(() => _locked = false);
        }
        _hadSession = true;
        _service.reload();
      case AuthChangeEvent.signedOut:
        _hadSession = false;
        _unlockedOnce = false;
        _service.reload();
        if (_locked) setState(() => _locked = false);
      default:
        _service.reload();
    }
  }

  @override
  void initState() {
    super.initState();
    _auth = Supabase.instance.client.auth.onAuthStateChange.listen(_onAuth,
        onError: (Object error) => noteProblem('app lock: sign-in', error));
    WidgetsBinding.instance.addObserver(this);
    mark('lock: reading the PIN setting');
    _service.reload();
    _locked = _service.settings.value != null;
    _service.settings.addListener(_onSettings);
    _checkColdStart();
  }

  /// Android may have closed the app since it was last used (Back on the
  /// home screen, swiping it away, low memory). Then the same rule applies
  /// as coming back to it: within the chosen time, no PIN. "Every time I
  /// leave the app" always asks.
  Future<void> _checkColdStart() async {
    final settings = _service.settings.value;
    if (settings == null || settings.timeoutMinutes <= 0) return;
    final leftAt = await _service.lastLeftAt();
    if (!mounted || leftAt == null) return;
    final lock = shouldLock(
      leftAt: leftAt,
      now: DateTime.now(),
      timeoutMinutes: settings.timeoutMinutes,
    );
    if (!lock && _locked && !_unlockedOnce) {
      setState(() {
        _locked = false;
        _unlockedOnce = true;
      });
    }
  }

  @override
  void dispose() {
    _auth?.cancel();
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
      // The camera, the gallery, the file picker and the save dialog all
      // pause us. Coming back from one of those is not leaving the app.
      if (_service.inOwnPicker) {
        _service.pausedForPicker();
        return;
      }
      if (_leftAt == null) {
        _leftAt = DateTime.now();
        // Locked already: the time away has not restarted.
        if (!_locked) _service.rememberLeftAt(_leftAt!);
      }
    } else if (state == AppLifecycleState.resumed) {
      if (_service.inOwnPicker) {
        _service.backFromPicker();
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
  /// What has been tapped so far. A keypad of its own, rather than the
  /// phone's keyboard: it is what a lock screen is expected to look like,
  /// and it cannot be autofilled or autocorrected.
  String _entered = '';
  late final PinAttempts _attempts =
      PinAttempts(AppLockService.instance.failedAttempts);
  String? _message;
  bool _checking = false;

  @override
  void initState() {
    super.initState();
    // Out of tries already, and the app was closed before it signed out.
    if (_attempts.isOut) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _signOut());
    } else if (AppLockService.instance.fingerprintOn) {
      _offerFingerprint();
    }
  }

  static const _fingerprint = FingerprintService();

  /// Shows the fingerprint key, which opens the prompt again.
  bool _fingerprintReady = false;
  bool _prompting = false;

  Future<void> _offerFingerprint() async {
    final available = await _fingerprint.available();
    // The lock can go again at once, when the time away was short.
    await Future<void>.delayed(const Duration(milliseconds: 150));
    if (!mounted || !available) return;
    setState(() => _fingerprintReady = true);
    await _askFingerprint();
  }

  Future<void> _askFingerprint() async {
    if (_prompting || _checking || _attempts.isOut) return;
    _prompting = true;
    final answer = await _fingerprint.ask();
    _prompting = false;
    // Too many wrong PINs meanwhile: only signing in again helps.
    if (!mounted || _attempts.isOut) return;
    switch (answer) {
      case FingerprintAnswer.ok:
        _attempts.reset();
        unawaited(AppLockService.instance.saveFailedAttempts(0));
        widget.onUnlocked();
      case FingerprintAnswer.changed:
        setState(() {
          _fingerprintReady = false;
          _message = 'The fingerprints on this phone changed. Enter your PIN, '
              'then turn this on again in Settings.';
        });
        try {
          await AppLockService.instance.setFingerprint(false);
        } catch (failure) {
          noteProblem('app lock gate: fingerprint off', failure);
        }
      case FingerprintAnswer.no:
        break;
    }
  }

  /// Signing out happens on the phone first; without a connection the server
  /// part fails, which must not leave the lock stuck.
  Future<void> _signOut() async {
    try {
      await Supabase.instance.client.auth.signOut();
    } catch (failure) {
      noteProblem('app lock gate: signOut', failure);
      if (mounted) setState(() => _checking = false);
    }
  }

  /// Counts a wrong PIN and saves the count before anything else is allowed.
  Future<void> _missed() async {
    if (_attempts.miss()) {
      await AppLockService.instance.saveFailedAttempts(_attempts.failed);
    }
  }

  String get _triesLeft => 'Wrong PIN. ${_attempts.left} '
      '${_attempts.left == 1 ? 'try' : 'tries'} left before you '
      'are signed out.';

  /// The PIN's length, when known: that many dots, and it unlocks as soon
  /// as the last digit is tapped.
  int? get _pinLength => widget.settings.pinLength;

  /// How many dots to draw. With the length not yet known, four to start
  /// with, growing as digits are typed.
  int get _dotCount =>
      _pinLength ?? (_entered.length < 4 ? 4 : _entered.length);

  void _tap(String digit) {
    if (_checking || _entered.length >= (_pinLength ?? 6)) return;
    // No tries left: only signing out is possible, also if it failed before.
    // With digits showing, the last try is still being typed in.
    if (_attempts.isOut && _entered.isEmpty) {
      _signOut();
      return;
    }
    HapticFeedback.selectionClick();
    setState(() {
      _entered += digit;
      _message = null;
    });
    final length = _pinLength;
    if (length != null) {
      if (_entered.length == length) _submit();
    } else if (_entered.length == 4 || _entered.length == 5) {
      // The length is not known yet, so try quietly at four and five digits.
      // The PIN may be longer, so nothing is said, but it counts as a try.
      _tryQuietly();
    } else if (_entered.length == 6) {
      _submit();
    }
  }

  Future<void> _tryQuietly() async {
    final pin = _entered;
    setState(() => _checking = true);
    await Future<void>.delayed(const Duration(milliseconds: 30));
    final ok = widget.settings.verify(pin);
    if (!mounted) return;
    if (ok) {
      _unlocked(pin);
      return;
    }
    await _missed();
    if (!mounted) return;
    setState(() => _checking = false);
  }

  void _unlocked(String pin) {
    _attempts.reset();
    unawaited(AppLockService.instance.saveFailedAttempts(0));
    // Kept from now on, so the right number of dots shows next time.
    if (_pinLength == null) {
      AppLockService.instance.rememberPinLength(pin.length);
    }
    widget.onUnlocked();
  }

  void _backspace() {
    if (_checking || _entered.isEmpty) return;
    HapticFeedback.selectionClick();
    // A miss already counted for these digits was the last one allowed.
    if (_attempts.isOut) {
      _checking = true;
      unawaited(_signOut());
      return;
    }
    _attempts.nextTry();
    setState(() => _entered = _entered.substring(0, _entered.length - 1));
  }

  Future<void> _submit() async {
    if (_checking) return;
    final pin = _entered;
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
      _unlocked(pin);
      return;
    }
    await _missed();
    if (!mounted) return;
    _entered = '';
    if (_attempts.isOut) {
      await _signOut();
      return;
    }
    _attempts.nextTry();
    setState(() {
      _checking = false;
      _message = _triesLeft;
    });
  }

  @override
  Widget build(BuildContext context) {
    return GradientBackdrop(
      child: Material(
        color: Colors.transparent,
        child: SafeArea(
          // The heading sits in the upper part of the screen and the keypad
          // in the lower part, where a thumb reaches, as a phone's own lock
          // screen does. On a short screen, or sideways, it scrolls instead.
          child: LayoutBuilder(
            builder: (context, box) => SingleChildScrollView(
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: box.maxHeight),
                child: IntrinsicHeight(
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 380),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 24, vertical: 16),
                        child: Column(
                          children: [
                            const Spacer(flex: 2),
                            Container(
                              width: 64,
                              height: 64,
                              decoration: const BoxDecoration(
                                gradient: AppGradients.primary,
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(Icons.lock_rounded,
                                  color: Colors.white, size: 30),
                            ),
                            const SizedBox(height: 20),
                            const Text(
                              'Enter your PIN',
                              style: TextStyle(
                                  fontSize: 24,
                                  fontWeight: FontWeight.w700,
                                  color: AppColors.ink),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              _checking
                                  ? 'Checking…'
                                  : 'Family Finance is locked',
                              style: const TextStyle(
                                  color: AppColors.inkSoft, fontSize: 14),
                            ),
                            const SizedBox(height: 28),
                            _dots(),
                            ConstrainedBox(
                              constraints:
                                  const BoxConstraints(minHeight: 40),
                              child: _message == null
                                  ? null
                                  : Padding(
                                      padding: const EdgeInsets.only(top: 14),
                                      child: Text(
                                        _message!,
                                        textAlign: TextAlign.center,
                                        style: const TextStyle(
                                            color: AppColors.negative,
                                            fontSize: 13),
                                      ),
                                    ),
                            ),
                            const Spacer(),
                            _keypad(),
                            const SizedBox(height: 12),
                            TextButton(
                              onPressed: () async {
                                // Only once really signed out: the PIN must
                                // not go while the figures are still open.
                                final auth = Supabase.instance.client.auth;
                                final userId = auth.currentUser?.id;
                                await _signOut();
                                if (userId != null &&
                                    auth.currentSession == null) {
                                  await AppLockService.instance
                                      .forgetPin(userId);
                                }
                              },
                              child: const Text('Forgot PIN? Sign out'),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// One dot for each digit of the PIN, filled as they are tapped.
  Widget _dots() {
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        for (var i = 0; i < _dotCount; i++)
          AnimatedContainer(
            duration: const Duration(milliseconds: 120),
            margin: const EdgeInsets.symmetric(horizontal: 9),
            width: i < _entered.length ? 17 : 15,
            height: i < _entered.length ? 17 : 15,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: i < _entered.length
                  ? AppColors.violet
                  : Colors.white.withValues(alpha: 0.75),
              border: Border.all(
                color: i < _entered.length
                    ? AppColors.violet
                    : AppColors.outline,
                width: 1.4,
              ),
            ),
          ),
      ],
    );
  }

  Widget _keypad() {
    return Column(
      children: [
        for (final row in const [
          ['1', '2', '3'],
          ['4', '5', '6'],
          ['7', '8', '9'],
        ])
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [for (final digit in row) _key(digit)],
          ),
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            // Keeps the 0 under the 8, the way a phone's own keypad sits.
            if (_fingerprintReady)
              _action(
                icon: Icons.fingerprint_rounded,
                onTap: _askFingerprint,
                semantics: 'Unlock with your fingerprint',
              )
            else
              _blank(),
            _key('0'),
            _action(
              icon: Icons.backspace_outlined,
              onTap: _backspace,
              semantics: 'Delete the last digit',
            ),
          ],
        ),
      ],
    );
  }

  Widget _key(String digit) => _action(
        label: digit,
        onTap: () => _tap(digit),
        semantics: digit,
      );

  Widget _blank() => const SizedBox(width: _keyCell, height: _keyRow);

  // Sized for a thumb: a phone's own keypad keys are about this big.
  static const double _keyCell = 96;
  static const double _keyRow = 86;
  static const double _keyFace = 74;

  Widget _action({
    String? label,
    IconData? icon,
    required VoidCallback onTap,
    required String semantics,
  }) {
    return Semantics(
      button: true,
      label: semantics,
      child: SizedBox(
        width: _keyCell,
        height: _keyRow,
        child: Center(
          child: Material(
            color: Colors.white.withValues(alpha: 0.72),
            shape: const CircleBorder(),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: _checking ? null : onTap,
              child: SizedBox(
                width: _keyFace,
                height: _keyFace,
                child: Center(
                  child: label != null
                      ? Text(
                          label,
                          style: const TextStyle(
                              fontSize: 30,
                              fontWeight: FontWeight.w600,
                              color: AppColors.ink),
                        )
                      : Icon(icon, size: 26, color: AppColors.inkSoft),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
