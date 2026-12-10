import '../theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';

class SetupScreen extends StatelessWidget {
  const SetupScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: Padding(
            padding: const EdgeInsets.all(28),
            child: Card(
              child: Padding(
                padding: const EdgeInsets.all(28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Icon(Icons.account_balance_wallet_rounded, size: 44, color: AppColors.violet),
                    const SizedBox(height: 18),
                    Text('Family Finance', style: Theme.of(context).textTheme.headlineMedium?.copyWith(fontWeight: FontWeight.bold)),
                    const SizedBox(height: 8),
                    const Text('Connect this application to your Supabase project to continue.'),
                    const SizedBox(height: 20),
                    const _ConfigLine(label: 'SUPABASE_URL', example: 'https://your-project.supabase.co'),
                    const SizedBox(height: 10),
                    const _ConfigLine(label: 'SUPABASE_PUBLISHABLE_KEY', example: 'sb_publishable_...'),
                    const SizedBox(height: 18),
                    const Text('These values are supplied at build/run time. Never use the service_role key in a mobile or web app.', style: TextStyle(color: AppColors.inkSoft, fontSize: 12)),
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

class _ConfigLine extends StatelessWidget {
  const _ConfigLine({required this.label, required this.example});
  final String label;
  final String example;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(label, style: const TextStyle(fontWeight: FontWeight.w700)),
        const SizedBox(height: 4),
        SelectableText(example, style: const TextStyle(fontFamily: 'monospace', color: AppColors.inkSoft)),
      ],
    );
  }
}
