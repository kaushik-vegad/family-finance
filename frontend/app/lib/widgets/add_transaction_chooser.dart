import '../theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';

import '../services/bill_picker.dart';

/// Asks where the bill is: the camera, or a file (a photo from the gallery,
/// a PDF invoice, or a CSV or Excel sheet). Returns null if they close it.
///
/// [canReadPhotos] is false on the web, where photos cannot be read.
Future<AddTransactionChoice?> showBillSourceChooser(
  BuildContext context, {
  required bool canReadPhotos,
}) {
  return showModalBottomSheet<AddTransactionChoice>(
    context: context,
    showDragHandle: true,
    backgroundColor: Colors.white,
    shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28))),
    builder: (sheetContext) => SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text('Scan a bill',
                style: TextStyle(fontSize: 21, fontWeight: FontWeight.w800)),
            const Text('Read on your phone, not uploaded anywhere',
                style: TextStyle(color: AppColors.inkSoft, fontSize: 13.5)),
            const SizedBox(height: 14),
            if (canReadPhotos)
              _option(
                sheetContext,
                icon: Icons.photo_camera_outlined,
                title: 'Take a photo',
                subtitle: 'Shop bills, restaurant bills',
                choice: AddTransactionChoice.takePhoto,
              ),
            _option(
              sheetContext,
              icon: Icons.upload_file_outlined,
              title: 'Choose a file',
              subtitle: canReadPhotos
                  ? 'A photo from your gallery, a PDF invoice, or a CSV or '
                      'Excel sheet'
                  : 'A PDF invoice, or a CSV or Excel sheet',
              choice: AddTransactionChoice.uploadPdf,
            ),
            if (!canReadPhotos)
              const Padding(
                padding: EdgeInsets.only(top: 4),
                child: Text('Scanning a photo works in the Android app.',
                    style: TextStyle(color: AppColors.inkSoft, fontSize: 12)),
              ),
          ],
        ),
      ),
    ),
  );
}

Widget _option(
  BuildContext context, {
  required IconData icon,
  required String title,
  required String subtitle,
  required AddTransactionChoice choice,
}) {
  return Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Tappable(
      borderRadius: BorderRadius.circular(16),
      onTap: () => Navigator.pop(context, choice),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: AppColors.outline),
        ),
        child: Row(
          children: [
            Container(
              width: 40,
              height: 40,
              decoration: BoxDecoration(
                color: const Color(0xFFE0F2FE),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, color: const Color(0xFF0369A1), size: 21),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(title,
                      style: const TextStyle(
                          fontWeight: FontWeight.w700, fontSize: 15)),
                  Text(subtitle,
                      style: const TextStyle(
                          color: AppColors.inkSoft, fontSize: 12.5)),
                ],
              ),
            ),
            const Icon(Icons.chevron_right_rounded, color: AppColors.inkSoft),
          ],
        ),
      ),
    ),
  );
}

/// What the + sheet was asked for: a kind of entry ('expense', 'income',
/// 'transfer'), 'scan' a bill, 'import' a statement, or [repeat] an entry.
class AddChoice {
  const AddChoice(this.kind, {this.repeat});
  final String kind;
  final Map<String, dynamic>? repeat;
}

/// The last few different entries, newest first, to add again in one tap.
List<Map<String, dynamic>> recentForRepeat(
    List<Map<String, dynamic>> rows, Set<String> reversedIds,
    {int count = 3}) {
  final seen = <String>{};
  final result = <Map<String, dynamic>>[];
  for (final row in rows) {
    if (row['reversal_of_id'] != null ||
        reversedIds.contains(row['id']?.toString())) {
      continue;
    }
    final key = [
      row['transaction_type'],
      row['account_id'],
      row['transfer_account_id'],
      (row['description'] ?? '').toString().trim().toLowerCase(),
      row['category_name'],
    ].join('|');
    if (!seen.add(key)) continue;
    result.add(row);
    if (result.length == count) break;
  }
  return result;
}

/// The + sheet: what to add.
Future<AddChoice?> showAddChooser(
  BuildContext context, {
  required List<Map<String, dynamic>> recent,
  required String Function(String? id) accountName,
  required String Function(int minor, String currency) money,
  required bool canImport,
}) {
  Widget tile(BuildContext ctx, IconData icon, String title, String subtitle,
      Color color, String kind) {
    return Material(
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: AppColors.outline.withValues(alpha: 0.9)),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: () => Navigator.pop(ctx, AddChoice(kind)),
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Icon(icon, color: color, size: 21),
              ),
              const SizedBox(height: 8),
              Text(title,
                  style: const TextStyle(
                      fontWeight: FontWeight.w700, fontSize: 15)),
              Text(subtitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: AppColors.inkSoft, fontSize: 12.5)),
            ],
          ),
        ),
      ),
    );
  }

  return showModalBottomSheet<AddChoice>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    builder: (ctx) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Add',
                style: TextStyle(fontSize: 20, fontWeight: FontWeight.w700)),
            const SizedBox(height: 12),
            GridView.count(
              crossAxisCount: 2,
              shrinkWrap: true,
              physics: const NeverScrollableScrollPhysics(),
              mainAxisSpacing: 10,
              crossAxisSpacing: 10,
              childAspectRatio: 1.45,
              children: [
                tile(ctx, Icons.remove_circle_outline, 'Expense',
                    'Money you spent', AppColors.pinkText, 'expense'),
                tile(ctx, Icons.add_circle_outline, 'Income',
                    'Salary, refund, gift', AppColors.positive, 'income'),
                tile(ctx, Icons.swap_horiz_rounded, 'Transfer',
                    'Between your accounts', AppColors.violet, 'transfer'),
                tile(ctx, Icons.document_scanner_outlined, 'Scan a bill',
                    'Photo, PDF, CSV or Excel', const Color(0xFF0369A1), 'scan'),
              ],
            ),
            if (canImport) ...[
              const SizedBox(height: 10),
              ListTile(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                  side: BorderSide(
                    color: AppColors.outline.withValues(alpha: 0.9),
                  ),
                ),
                tileColor: Colors.white,
                leading: const Icon(Icons.upload_file_outlined,
                    color: AppColors.violet),
                title: const Text('Import a bank statement',
                    style: TextStyle(fontWeight: FontWeight.w700)),
                subtitle: const Text('PDF, CSV or Excel · many entries at once'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.pop(ctx, const AddChoice('import')),
              ),
            ],
            if (recent.isNotEmpty) ...[
              const SizedBox(height: 16),
              Text('Again',
                  style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                      color: AppColors.inkSoft)),
              for (final row in recent)
                () {
                  final type = row['transaction_type']?.toString() ?? '';
                  final description =
                      (row['description'] ?? '').toString().trim();
                  final category = (row['category_name'] ?? '').toString();
                  final title = description.isNotEmpty
                      ? description
                      : category.isNotEmpty
                          ? category
                          : 'Transfer';
                  final where = type == 'transfer'
                      ? '${accountName(row['account_id']?.toString())} → '
                          '${accountName(row['transfer_account_id']?.toString())}'
                      : '${category.isEmpty ? '' : '$category · '}'
                          '${accountName(row['account_id']?.toString())}';
                  final amount = (row['amount_minor'] as num?)?.toInt() ?? 0;
                  return ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      type == 'income'
                          ? Icons.south_west
                          : type == 'transfer'
                              ? Icons.swap_horiz_rounded
                              : Icons.north_east,
                      color: AppColors.violet,
                    ),
                    title: Text(title,
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                    subtitle: Text(where,
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                    trailing: Text(
                      money(amount, row['currency_code']?.toString() ?? 'INR'),
                      style: const TextStyle(
                        fontWeight: FontWeight.w700,
                        fontFeatures: [FontFeature.tabularFigures()],
                      ),
                    ),
                    onTap: () => Navigator.pop(
                        ctx, AddChoice('repeat', repeat: row)),
                  );
                }(),
              Text('One tap fills the form with today’s date.',
                  style: TextStyle(color: AppColors.inkSoft, fontSize: 12)),
            ],
          ],
        ),
      ),
    ),
  );
}
