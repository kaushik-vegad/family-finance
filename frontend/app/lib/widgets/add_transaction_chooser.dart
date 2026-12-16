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
