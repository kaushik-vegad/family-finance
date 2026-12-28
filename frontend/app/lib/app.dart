import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'screens/dashboard_screen.dart';
import 'screens/household_setup_screen.dart';
import 'screens/login_screen.dart';
import 'screens/setup_screen.dart';
import 'theme/app_theme.dart';
import 'widgets/app_lock_gate.dart';
import 'widgets/skeleton.dart';
import 'services/connection_trouble.dart';
import 'services/local_snapshot.dart';
import 'services/perf_log.dart';

class FamilyFinanceApp extends StatelessWidget {
  const FamilyFinanceApp({super.key, required this.supabaseConfigured});

  final bool supabaseConfigured;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Family Finance',
      debugShowCheckedModeBanner: false,
      theme: buildAppTheme(),
      // The lock sits above every page, not only the first one: pages
      // opened on top (Spend, an account, a form) were drawn over it, so
      // the PIN did not show on them.
      builder: supabaseConfigured
          ? (context, child) => AppLockGate(child: child ?? const SizedBox())
          : null,
      home: !supabaseConfigured
          ? const SetupScreen()
          : const _AuthenticationGate(),
    );
  }
}

class _AuthenticationGate extends StatelessWidget {
  const _AuthenticationGate();

  @override
  Widget build(BuildContext context) {
    final client = Supabase.instance.client;
    return StreamBuilder<AuthState>(
      stream: client.auth.onAuthStateChange,
      builder: (context, snapshot) {
        final session = client.auth.currentSession;
        if (session == null) return const LoginScreen();
        return const _WorkspaceGate();
      },
    );
  }
}

class _WorkspaceGate extends StatefulWidget {
  const _WorkspaceGate();

  @override
  State<_WorkspaceGate> createState() => _WorkspaceGateState();
}

class _WorkspaceGateState extends State<_WorkspaceGate> {
  late Future<List<Map<String, dynamic>>> _householdsFuture;

  /// The workspaces kept on the phone from last time, shown at once while
  /// the fresh list loads. Null when there are none.
  List<Map<String, dynamic>>? _kept;

  @override
  void initState() {
    super.initState();
    _householdsFuture = _loadHouseholds();
    _loadKept();
  }

  Future<void> _loadKept() async {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) return;
    final kept = await const LocalSnapshot().load(user.id, 'workspaces');
    if (kept is! List || kept.isEmpty || !mounted) return;
    setState(() {
      _kept = [for (final row in kept) Map<String, dynamic>.from(row as Map)];
    });
    mark('start: workspaces shown from the phone');
  }

  Future<List<Map<String, dynamic>>> _loadHouseholds() async {
    final client = Supabase.instance.client;
    final user = client.auth.currentUser;
    if (user == null) return [];
    // One request: each membership brings its workspace with it, where two
    // used to go one after the other.
    final rows = await timed(
        'start: my workspaces',
        () => client
            .from('household_members')
            .select(
                'role, households(id, name, base_currency, workspace_type, created_at)')
            .eq('user_id', user.id));
    final households = [
      for (final row in rows)
        if (row['households'] is Map)
          Map<String, dynamic>.from(row['households'] as Map),
    ]..sort((a, b) => (a['created_at']?.toString() ?? '')
        .compareTo(b['created_at']?.toString() ?? ''));
    await const LocalSnapshot().save(user.id, 'workspaces', households);
    return households;
  }

  /// Changes when a workspace is added, removed or renamed, so the dashboard
  /// starts afresh on the new list rather than keeping the old one.
  static String _signature(List<Map<String, dynamic>> households) => [
        for (final h in households) '${h['id']}:${h['name']}',
      ].join('|');

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<Map<String, dynamic>>>(
      future: _householdsFuture,
      builder: (context, snapshot) {
        final kept = _kept;
        if (snapshot.connectionState != ConnectionState.done) {
          // Open on last time's workspaces rather than a spinner.
          if (kept != null) {
            return DashboardScreen(
                key: ValueKey(_signature(kept)), households: kept);
          }
          // The very first start, with nothing kept yet: the outline of
          // Home rather than a spinner.
          return const GradientBackdrop(
            child: Scaffold(
              backgroundColor: Colors.transparent,
              body: SafeArea(child: SkeletonPage(SkeletonLayout.home)),
            ),
          );
        }
        if (snapshot.hasError) {
          // Already open on the kept list: stay there. The dashboard says
          // for itself if it cannot reach the server.
          if (kept != null) {
            return DashboardScreen(
                key: ValueKey(_signature(kept)), households: kept);
          }
          return Scaffold(
            body: Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.cloud_off_outlined, size: 42),
                    const SizedBox(height: 12),
                    const Text('Could not load your workspaces.'),
                    const SizedBox(height: 8),
                    Text(
                        isConnectionTrouble(snapshot.error!)
                            ? 'There is no internet connection, or the server '
                                'cannot be reached. Your account is safe.'
                            : '${snapshot.error}',
                        textAlign: TextAlign.center),
                    const SizedBox(height: 16),
                    FilledButton(
                      onPressed: () =>
                          setState(() => _householdsFuture = _loadHouseholds()),
                      child: const Text('Try again'),
                    ),
                    TextButton(
                      onPressed: () => Supabase.instance.client.auth.signOut(),
                      child: const Text('Sign out'),
                    ),
                  ],
                ),
              ),
            ),
          );
        }
        final households = snapshot.data ?? [];
        if (households.isEmpty) return const HouseholdSetupScreen();
        // The same key as the kept list when nothing changed, so the
        // dashboard already on screen carries on instead of starting over.
        return DashboardScreen(
            key: ValueKey(_signature(households)), households: households);
      },
    );
  }
}
