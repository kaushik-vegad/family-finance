import 'package:material_ui/material_ui.dart';

import '../models/money_format.dart';
import '../theme/app_theme.dart';

/// The top of a full-page form, as in the mockups: a round close button,
/// the title, and Save as a pill on the right.
class FormPageHeader extends StatelessWidget {
  const FormPageHeader({
    super.key,
    required this.title,
    required this.onSave,
    this.saveLabel = 'Save',
  });

  final String title;
  final VoidCallback? onSave;
  final String saveLabel;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
      child: Row(
        children: [
          Material(
            color: Colors.white,
            shape: CircleBorder(
              side: BorderSide(color: AppColors.outline.withValues(alpha: 0.9)),
            ),
            child: InkWell(
              customBorder: const CircleBorder(),
              onTap: () => Navigator.of(context).pop(),
              child: const SizedBox(
                width: 42,
                height: 42,
                child: Icon(Icons.close_rounded, size: 20, color: AppColors.ink),
              ),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style:
                    const TextStyle(fontSize: 18, fontWeight: FontWeight.w700)),
          ),
          FilledButton(
            onPressed: onSave,
            style: FilledButton.styleFrom(
              minimumSize: const Size(0, 42),
              tapTargetSize: MaterialTapTargetSize.padded,
              padding: const EdgeInsets.symmetric(horizontal: 18),
              shape: const StadiumBorder(),
              textStyle:
                  const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
            ),
            child: Text(saveLabel),
          ),
        ],
      ),
    );
  }
}

/// A currency sign that stays inside a money field even when it is empty.
Widget moneyPrefix(String currency) => Padding(
      padding: const EdgeInsets.only(left: 14, right: 4),
      child: Text(currencySymbol(currency).trim(),
          style: const TextStyle(
              fontSize: 15, fontWeight: FontWeight.w600, color: AppColors.ink)),
    );

const moneyPrefixConstraints = BoxConstraints(minWidth: 0, minHeight: 0);
