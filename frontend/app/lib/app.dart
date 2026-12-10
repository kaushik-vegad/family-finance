import 'package:material_ui/material_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'screens/dashboard_screen.dart';
import 'screens/household_setup_screen.dart';
import 'screens/login_screen.dart';
import 'screens/setup_screen.dart';
import 'widgets/app_lock_gate.dart';

class FamilyFinanceApp extends StatelessWidget {
  const FamilyFinanceApp({super.key, required this.supabaseConfigured});

  final bool supabaseConfigured;

  @override
  Widget build(BuildContext context) {
    const seed = Color(0xFF246BFD);
    return MaterialApp(
      title: 'Family Finance',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme:
            ColorScheme.fromSeed(seedColor: seed, brightness: Brightness.light),
        scaffoldBackgroundColor: const Color(0xFFF6F8FC),
        cardTheme: CardThemeData(
          color: Colors.white,
          elevation: 0,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
          margin: EdgeInsets.zero,
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: const Color(0xFFF7F8FA),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: BorderSide.none,
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: Color(0xFFE5E9F0)),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(12),
            borderSide: const BorderSide(color: seed, width: 1.4),
          ),
        ),
      ),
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
        return const AppLockGate(child: _WorkspaceGate());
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

  @override
  void initState() {
    super.initState();
    _householdsFuture = _loadHouseholds();
  }

  Future<List<Map<String, dynamic>>> _loadHouseholds() async {
    final client = Supabase.instance.client;
    final user = client.auth.currentUser;
    if (user == null) return [];
    final memberships = await client
        .from('household_members')
        .select('household_id, role')
        .eq('user_id', user.id);
    final ids =
        memberships.map((row) => row['household_id'] as String).toList();
    if (ids.isEmpty) return [];
    return client
        .from('households')
        .select('id, name, base_currency, workspace_type, created_at')
        .inFilter('id', ids)
        .order('created_at');
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<List<Map<String, dynamic>>>(
      future: _householdsFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const Scaffold(
              body: Center(child: CircularProgressIndicator()));
        }
        if (snapshot.hasError) {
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
                    Text('${snapshot.error}', textAlign: TextAlign.center),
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
        return DashboardScreen(households: households);
      },
    );
  }
}
