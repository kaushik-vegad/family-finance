import '../theme/app_theme.dart';
import 'package:material_ui/material_ui.dart';

import '../services/bill_picker.dart';

/// Asks how the person wants to start a new transaction: typing it in, or from
/// a bill (photo or PDF). Returns null if they close the dialog.
///
/// [canReadPhotos] is false on the web, where only a PDF bill can be read.
Future<AddTransactionChoice?> showAddTransactionChooser(
  BuildContext context, {
  required bool canReadPhotos,
}) {
  return showDialog<AddTransactionChoice>(
    context: context,
    builder: (dialogContext) => SimpleDialog(
      title: const Text('Add transaction'),
      children: [
        _option(
          dialogContext,
          icon: Icons.edit_outlined,
          title: 'Enter manually',
          subtitle: 'Type the amount, date and category yourself',
          choice: AddTransactionChoice.manual,
        ),
        if (canReadPhotos) ...[
          _option(
            dialogContext,
            icon: Icons.photo_camera_outlined,
            title: 'Take a photo of a bill',
            subtitle: 'Read on your phone, not uploaded',
            choice: AddTransactionChoice.takePhoto,
          ),
          _option(
            dialogContext,
            icon: Icons.photo_library_outlined,
            title: 'Choose a bill photo',
            subtitle: 'From your gallery',
            choice: AddTransactionChoice.choosePhoto,
          ),
        ],
        _option(
          dialogContext,
          icon: Icons.picture_as_pdf_outlined,
          title: 'Upload a bill (PDF)',
          subtitle: 'Amazon, Flipkart, Swiggy, Zepto and other invoices',
          choice: AddTransactionChoice.uploadPdf,
        ),
        if (!canReadPhotos)
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 4),
            child: Text(
              'Scanning a photo works in the Android app.',
              style: TextStyle(color: Colors.grey.shade700, fontSize: 12),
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
                  style: TextStyle(color: Colors.grey.shade700, fontSize: 12)),
            ],
          ),
        ),
      ],
    ),
  );
}
