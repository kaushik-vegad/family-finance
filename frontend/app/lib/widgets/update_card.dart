import 'package:material_ui/material_ui.dart';

import '../models/app_release.dart';
import '../services/app_release_service.dart';
import '../theme/app_theme.dart';

/// "Version 0.2.13 is ready", with Update and Later.
class UpdateCard extends StatelessWidget {
  const UpdateCard({super.key, required this.release, required this.onLater});

  final AppRelease release;
  final VoidCallback onLater;

  Future<void> _open(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    if (await AppReleaseService().open(release)) return;
    messenger.showSnackBar(SnackBar(
        content: SelectableText('Open this address: ${release.downloadUrl}')));
  }

  @override
  Widget build(BuildContext context) => SoftCard(
        padding: const EdgeInsets.fromLTRB(16, 14, 10, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                const Icon(Icons.system_update_rounded,
                    color: AppColors.violet, size: 22),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Version ${release.versionName} is ready',
                          style: const TextStyle(
                              fontWeight: FontWeight.w800, fontSize: 15.5)),
                      Text(
                          release.notes.isEmpty
                              ? 'Install it over this one. Your data stays.'
                              : release.notes,
                          style: const TextStyle(
                              color: AppColors.inkSoft, fontSize: 12.5)),
                    ],
                  ),
                ),
              ],
            ),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(onPressed: onLater, child: const Text('Later')),
                TextButton(
                    onPressed: () => _open(context),
                    child: const Text('Update')),
              ],
            ),
          ],
        ),
      );
}
