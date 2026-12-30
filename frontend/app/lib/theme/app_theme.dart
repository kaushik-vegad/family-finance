import 'package:material_ui/material_ui.dart';

/// Colours for the soft-gradient look: sky blue, violet and pink on white.
///
/// Text colours were chosen to keep at least 4.5:1 contrast on white. The
/// brighter cyan and pink are for large numbers, gradients and shapes only.
class AppColors {
  const AppColors._();

  static const Color background = Color(0xFFF3F4FF);
  static const Color ink = Color(0xFF1B1840);
  static const Color inkSoft = Color(0xFF4B4A74);
  static const Color outline = Color(0xFFE6E5F6);

  static const Color sky = Color(0xFF38BDF8);
  static const Color skyText = Color(0xFF0C7FB0);
  static const Color violet = Color(0xFF6D28D9);
  static const Color violetSoft = Color(0xFF8B5CF6);
  static const Color lilac = Color(0xFFC084FC);
  static const Color pink = Color(0xFFEC4899);
  static const Color pinkText = Color(0xFFC026A3);

  static const Color positive = Color(0xFF15803D);
  static const Color negative = Color(0xFFB91C1C);
}

class AppGradients {
  const AppGradients._();

  /// Buttons, active navigation and the hero card.
  static const LinearGradient primary = LinearGradient(
    begin: Alignment.centerLeft,
    end: Alignment.centerRight,
    colors: [AppColors.lilac, Color(0xFF6D8BFF), AppColors.sky],
    stops: [0, 0.55, 1],
  );

  /// A pale version for cards that carry dark text.
  static const LinearGradient heroSoft = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFFD3EEFF), Color(0xFFE0DBFF), Color(0xFFF3DDFF)],
    stops: [0, 0.55, 1],
  );

  /// A deeper version of [hero] with enough contrast for small white text.
  static const LinearGradient heroDeep = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [Color(0xFF6D28D9), Color(0xFF4F6BFF), Color(0xFF0C7FB0)],
    stops: [0, 0.6, 1],
  );

  static const LinearGradient hero = LinearGradient(
    begin: Alignment.topLeft,
    end: Alignment.bottomRight,
    colors: [AppColors.sky, Color(0xFF7C8CFF), AppColors.lilac],
    stops: [0, 0.55, 1],
  );
}

/// Soft shadow shared by cards.
const List<BoxShadow> appCardShadow = [
  BoxShadow(
    color: Color(0x1A6366F1),
    blurRadius: 28,
    offset: Offset(0, 10),
  ),
];

ThemeData buildAppTheme() {
  final scheme = ColorScheme.fromSeed(
    seedColor: AppColors.violetSoft,
    brightness: Brightness.light,
  ).copyWith(
    primary: AppColors.violet,
    secondary: AppColors.skyText,
    tertiary: AppColors.pinkText,
    surface: Colors.white,
    onSurface: AppColors.ink,
    error: AppColors.negative,
  );

  const pill = StadiumBorder();

  return ThemeData(
    useMaterial3: true,
    fontFamily: 'Outfit',
    colorScheme: scheme,
    scaffoldBackgroundColor: AppColors.background,
    // A touch is seen at once, before the page behind it has opened.
    splashFactory: InkRipple.splashFactory,
    splashColor: AppColors.violet.withValues(alpha: 0.16),
    highlightColor: AppColors.violet.withValues(alpha: 0.08),
    appBarTheme: const AppBarTheme(
      backgroundColor: Colors.transparent,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      foregroundColor: AppColors.ink,
    ),
    cardTheme: CardThemeData(
      color: Colors.white,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shadowColor: const Color(0x1A6366F1),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(24),
        side: BorderSide(color: AppColors.outline.withValues(alpha: 0.9)),
      ),
      margin: EdgeInsets.zero,
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(28)),
      // Phones in landscape have very little height, and less again with the
      // keyboard up. The default inset leaves a dialog with almost no room
      // for its own content, so keep the margins small and let the content
      // scroll inside what is left.
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: Colors.white,
      surfaceTintColor: Colors.transparent,
      elevation: 8,
      shadowColor: const Color(0x336366F1),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
      textStyle: const TextStyle(
          color: AppColors.ink, fontSize: 14, fontWeight: FontWeight.w500),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(64, 48),
        shape: pill,
        textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(64, 48),
        shape: pill,
        foregroundColor: AppColors.violet,
        side: const BorderSide(color: Color(0xFFA78BFA), width: 1.5),
        textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        shape: pill,
        foregroundColor: AppColors.violet,
      ),
    ),
    floatingActionButtonTheme: const FloatingActionButtonThemeData(
      backgroundColor: AppColors.violet,
      foregroundColor: Colors.white,
      shape: StadiumBorder(),
    ),
    chipTheme: ChipThemeData(
      shape: const StadiumBorder(),
      side: const BorderSide(color: Color(0xFFD4D3F0)),
      backgroundColor: Colors.white,
      selectedColor: const Color(0xFFF5F0FF),
      labelStyle: const TextStyle(color: AppColors.inkSoft),
    ),
    // As in the mockups: white boxes with a soft violet-grey line.
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: Colors.white,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: Color(0xFFD9D6F3)),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: Color(0xFFD9D6F3)),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(14),
        borderSide: const BorderSide(color: AppColors.violet, width: 1.6),
      ),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: Colors.white,
      surfaceTintColor: Colors.transparent,
      indicatorColor: const Color(0xFFEDE9FE),
      indicatorShape: pill,
    ),
    dividerTheme: const DividerThemeData(color: AppColors.outline),
    progressIndicatorTheme: const ProgressIndicatorThemeData(
      color: AppColors.violetSoft,
      linearTrackColor: Color(0xFFEEEDFB),
      linearMinHeight: 8,
      borderRadius: BorderRadius.all(Radius.circular(99)),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
    ),
  );
}

/// The sky-blue and lilac glow behind a screen. Put it around a Scaffold body.
class GradientBackdrop extends StatelessWidget {
  const GradientBackdrop({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: const BoxDecoration(
        color: AppColors.background,
        gradient: RadialGradient(
          center: Alignment.topLeft,
          radius: 1.1,
          colors: [Color(0xFFD5F1FF), AppColors.background],
        ),
      ),
      child: DecoratedBox(
        decoration: const BoxDecoration(
          gradient: RadialGradient(
            center: Alignment.bottomRight,
            radius: 1.0,
            colors: [Color(0x66F3D9FF), Color(0x00F3D9FF)],
          ),
        ),
        child: child,
      ),
    );
  }
}

/// A rounded white card with the soft shadow, used on the dashboard.
class SoftCard extends StatelessWidget {
  const SoftCard({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.all(20),
  });

  final Widget child;
  final EdgeInsetsGeometry padding;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: AppColors.outline.withValues(alpha: 0.9)),
        boxShadow: appCardShadow,
      ),
      // A tap inside shows on this, in front of the white; without it the
      // ripple is drawn behind the card, where nobody sees it.
      child: Material(
        type: MaterialType.transparency,
        child: Padding(padding: padding, child: child),
      ),
    );
  }
}

/// Something with its own background that can be tapped. The ripple shows in
/// front of [child]; an InkWell around a coloured box draws it behind. For
/// boxes with nothing else to tap inside.
class Tappable extends StatelessWidget {
  const Tappable({
    super.key,
    required this.child,
    required this.onTap,
    this.borderRadius,
  });

  final Widget child;
  final VoidCallback? onTap;
  final BorderRadius? borderRadius;

  @override
  Widget build(BuildContext context) {
    return MergeSemantics(
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          child,
          Positioned.fill(
            child: Material(
              type: MaterialType.transparency,
              child: InkWell(borderRadius: borderRadius, onTap: onTap),
            ),
          ),
        ],
      ),
    );
  }
}

/// Small uppercase title used at the top of a card.
class CardTitle extends StatelessWidget {
  const CardTitle(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text.toUpperCase(),
      style: const TextStyle(
        fontSize: 12,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.8,
        color: AppColors.inkSoft,
      ),
    );
  }
}

/// A pill button filled with the main gradient.
class GradientButton extends StatelessWidget {
  const GradientButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.icon,
  });

  final String label;
  final VoidCallback? onPressed;
  final IconData? icon;

  @override
  Widget build(BuildContext context) {
    final enabled = onPressed != null;
    return Opacity(
      opacity: enabled ? 1 : 0.5,
      child: DecoratedBox(
        decoration: BoxDecoration(
          gradient: AppGradients.primary,
          borderRadius: BorderRadius.circular(999),
          boxShadow: const [
            BoxShadow(
              color: Color(0x477C5CFF),
              blurRadius: 20,
              offset: Offset(0, 8),
            ),
          ],
        ),
        child: Material(
          color: Colors.transparent,
          shape: const StadiumBorder(),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: onPressed,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 13),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (icon != null) ...[
                    Icon(icon, size: 18, color: Colors.white),
                    const SizedBox(width: 8),
                  ],
                  Text(
                    label,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Large light page title with a one-line description, used at the top of
/// every screen.
class ScreenTitle extends StatelessWidget {
  const ScreenTitle({super.key, required this.title, this.subtitle});

  final String title;
  final String? subtitle;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: const TextStyle(
            fontSize: 30,
            height: 1.15,
            fontWeight: FontWeight.w400,
            color: AppColors.ink,
          ),
        ),
        if (subtitle != null) ...[
          const SizedBox(height: 6),
          Text(
            subtitle!,
            style: const TextStyle(
              fontSize: 14,
              height: 1.35,
              color: AppColors.inkSoft,
            ),
          ),
        ],
      ],
    );
  }
}

/// A form error that scrolls itself into view when it appears.
///
/// Dialogs keep their error message below the fields. On a small screen that
/// can be off-screen, so the message looked like nothing happened until the
/// person scrolled.
class DialogErrorText extends StatefulWidget {
  const DialogErrorText(this.message, {super.key});

  final String message;

  @override
  State<DialogErrorText> createState() => _DialogErrorTextState();
}

class _DialogErrorTextState extends State<DialogErrorText> {
  @override
  void initState() {
    super.initState();
    _reveal();
  }

  @override
  void didUpdateWidget(DialogErrorText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.message != widget.message) _reveal();
  }

  void _reveal() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      Scrollable.ensureVisible(
        context,
        duration: const Duration(milliseconds: 200),
        curve: Curves.easeOut,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      liveRegion: true,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
          color: const Color(0xFFFEE9E9),
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Icon(Icons.error_outline,
                size: 18, color: AppColors.negative),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                widget.message,
                style: const TextStyle(
                  color: AppColors.negative,
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
