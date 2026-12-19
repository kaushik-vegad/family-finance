import '../theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';

import '../services/bill_picker.dart';

/// Asks where the bill is: the camera, the gallery, or a PDF. Returns null if
/// they close the dialog.
///
/// [canReadPhotos] is false on the web, where only a PDF bill can be read.
Future<AddTransactionChoice?> showBillSourceChooser(
  BuildContext context, {
  required bool canReadPhotos,
}) {
  return showDialog<AddTransactionChoice>(
    context: context,
    builder: (dialogContext) => SimpleDialog(
      title: const Text('Read a bill'),
      children: [
        if (canReadPhotos) ...[
          _option(
            dialogContext,
            icon: Icons.photo_camera_outlined,
            title: 'Take a photo',
            subtitle: 'Read on your phone, not uploaded',
            choice: AddTransactionChoice.takePhoto,
          ),
          _option(
            dialogContext,
            icon: Icons.photo_library_outlined,
            title: 'Choose from gallery',
            subtitle: 'A photo you already have',
            choice: AddTransactionChoice.choosePhoto,
          ),
        ],
        _option(
          dialogContext,
          icon: Icons.picture_as_pdf_outlined,
          title: 'Upload a PDF bill',
          subtitle: 'Amazon, Flipkart, Swiggy, Zepto and other invoices',
          choice: AddTransactionChoice.uploadPdf,
        ),
        if (!canReadPhotos)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 4),
            child: Text(
              'Scanning a photo works in the Android app.',
              style: TextStyle(color: AppColors.inkSoft, fontSize: 12),
            ),
          ),
      ],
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
  return SimpleDialogOption(
    onPressed: () => Navigator.pop(context, choice),
    child: Row(
      children: [
        Icon(icon, color: AppColors.violet),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
              Text(subtitle,
                  style: TextStyle(color: AppColors.inkSoft, fontSize: 12)),
            ],
          ),
        ),
      ],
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
        borderRadius: BorderRadius.circular(18),
        side: const BorderSide(color: Color(0xFFEEEDF8)),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(18),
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
                    'Photo, gallery or PDF', const Color(0xFF0369A1), 'scan'),
              ],
            ),
            if (canImport) ...[
              const SizedBox(height: 10),
              ListTile(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                  side: const BorderSide(color: Color(0xFFEEEDF8)),
                ),
                tileColor: Colors.white,
                leading: const Icon(Icons.upload_file_outlined,
                    color: AppColors.violet),
                title: const Text('Import a bank statement',
                    style: TextStyle(fontWeight: FontWeight.w700)),
                subtitle: const Text('PDF or CSV · many entries at once'),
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
                      style: const TextStyle(fontWeight: FontWeight.w700),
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
