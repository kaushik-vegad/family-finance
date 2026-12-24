import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../models/money_format.dart';
import '../models/pending_entry.dart';
import '../services/outbox.dart';
import '../theme/app_theme.dart';

/// Entries added without a connection. Hidden when there are none.
class PendingEntriesCard extends StatefulWidget {
  const PendingEntriesCard({super.key, this.space = 0});

  /// Room below the card, when it shows.
  final double space;

  @override
  State<PendingEntriesCard> createState() => _PendingEntriesCardState();
}

class _PendingEntriesCardState extends State<PendingEntriesCard> {
  final Outbox _outbox = Outbox.instance;
  bool _busy = false;

  void _say(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() => _busy = true);
    try {
      await action();
    } catch (error) {
      _say('That did not work: $error');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _saveNow() async {
    await _outbox.sync();
    if (_outbox.waiting.value.any((e) => e.problem == null)) {
      _say('Still no connection. They are safe on this phone.');
    }
  }

  Future<void> _remove(PendingEntry entry) async {
    final sure = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Remove this entry?'),
        content: Text('${entry.title} was never saved. It will be gone.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('Keep')),
          FilledButton(
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('Remove')),
        ],
      ),
    );
    if (sure != true) return;
    if (!await _outbox.remove(entry.ref)) {
      _say('It is being saved right now.');
    }
  }

  Widget _row(PendingEntry entry) {
    final date = entry.date;
    final problem = entry.problem;
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(entry.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w600)),
              ),
              const SizedBox(width: 8),
              Text(
                '${moneyFormat(entry.currency).format(entry.amountMinor / 100)}'
                '${date == null ? '' : ' · ${DateFormat('d MMM').format(date)}'}',
                style: const TextStyle(fontSize: 13),
              ),
            ],
          ),
          if (problem != null) ...[
            const SizedBox(height: 2),
            Text('Not accepted: $problem',
                style:
                    const TextStyle(color: AppColors.negative, fontSize: 12.5)),
            Row(
              children: [
                TextButton(
                    onPressed:
                        _busy ? null : () => _run(() => _outbox.retry(entry)),
                    child: const Text('Try again')),
                TextButton(
                    onPressed: _busy ? null : () => _run(() => _remove(entry)),
                    child: const Text('Remove')),
              ],
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) =>
      ValueListenableBuilder<List<PendingEntry>>(
        valueListenable: _outbox.waiting,
        builder: (context, entries, _) {
          if (entries.isEmpty) return const SizedBox.shrink();
          final n = entries.length;
          return Padding(
            padding: EdgeInsets.only(bottom: widget.space),
            child: SoftCard(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.cloud_upload_outlined,
                          color: AppColors.violet, size: 22),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                            '$n ${n == 1 ? 'entry' : 'entries'} not saved yet',
                            style: const TextStyle(
                                fontWeight: FontWeight.w800, fontSize: 15.5)),
                      ),
                      if (entries.any((e) => e.problem == null))
                        TextButton(
                            onPressed: _busy ? null : () => _run(_saveNow),
                            child: Text(_busy ? 'Trying…' : 'Save now')),
                    ],
                  ),
                  const Text(
                    'Kept on this phone and saved when you are online. '
                    'Balances and other people see them then.',
                    style: TextStyle(color: AppColors.inkSoft, fontSize: 12.5),
                  ),
                  for (final entry in entries) _row(entry),
                ],
              ),
            ),
          );
        },
      );
}
