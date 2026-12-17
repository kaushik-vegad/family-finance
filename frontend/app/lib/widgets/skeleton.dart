// Placeholders in the shape of what is loading.
//
// A spinner says only that something is happening. A skeleton shows the
// layout that is about to appear — the cards, the rows, the chart — so the
// page feels nearly there and nothing jumps when the figures arrive. A soft
// sheen passes over it while it waits, and stays still for anyone who has
// asked their phone for fewer animations.

import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';

/// The gentle pulse shared by every [SkeletonBox] beneath it: one animation
/// for the whole page, so the shapes breathe together rather than each on its
/// own.
class Shimmer extends StatefulWidget {
  const Shimmer({super.key, required this.child});

  final Widget child;

  @override
  State<Shimmer> createState() => _ShimmerState();
}

class _ShimmerState extends State<Shimmer> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1300),
  );

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Still for anyone who has turned animations down on their phone.
    if (MediaQuery.of(context).disableAnimations) {
      _controller.stop();
    } else if (!_controller.isAnimating) {
      _controller.repeat(reverse: true);
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'Loading',
      liveRegion: true,
      child: ExcludeSemantics(
        child: _Pulse(notifier: _controller, child: widget.child),
      ),
    );
  }
}

class _Pulse extends InheritedNotifier<Animation<double>> {
  const _Pulse({required super.notifier, required super.child});

  static Animation<double>? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_Pulse>()?.notifier;
}

/// One grey shape: a line of text, a number, an icon, a bar.
class SkeletonBox extends StatelessWidget {
  const SkeletonBox({
    super.key,
    this.width,
    required this.height,
    this.radius = 8,
    this.circle = false,
  });

  final double? width;
  final double height;
  final double radius;
  final bool circle;

  static const Color _dim = Color(0xFFE6E5F5);
  static const Color _bright = Color(0xFFF3F2FB);

  @override
  Widget build(BuildContext context) {
    final pulse = _Pulse.of(context);
    final t = pulse == null ? 0.0 : Curves.easeInOut.transform(pulse.value);
    return Container(
      width: circle ? height : width,
      height: height,
      decoration: BoxDecoration(
        color: Color.lerp(_dim, _bright, t),
        shape: circle ? BoxShape.circle : BoxShape.rectangle,
        borderRadius: circle ? null : BorderRadius.circular(radius),
      ),
    );
  }
}

/// A white card holding placeholders, shaped like the app's own cards.
class SkeletonCard extends StatelessWidget {
  const SkeletonCard({super.key, required this.child, this.padding = 16});

  final Widget child;
  final double padding;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: EdgeInsets.all(padding),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: AppColors.outline),
      ),
      child: child,
    );
  }
}

/// The kinds of page that load, each with its own outline.
enum SkeletonLayout {
  /// Home: the hero figure, this month, a chart.
  home,

  /// A list of entries: tiles on top, then rows with an icon and an amount.
  list,

  /// Cards with progress bars: budgets, goals, loans, investments.
  cards,

  /// A report: tiles, a chart, a table.
  report,

  /// A settings page: labelled fields.
  form,
}

/// A whole page of placeholders.
///
/// [withTitle] adds the page heading; leave it out where the real heading is
/// already on screen above the part that is loading.
class SkeletonPage extends StatelessWidget {
  const SkeletonPage(
    this.layout, {
    super.key,
    this.withTitle = true,
    this.scrollable = true,
  });

  final SkeletonLayout layout;
  final bool withTitle;

  /// False where the skeleton sits inside a page that already scrolls.
  final bool scrollable;

  @override
  Widget build(BuildContext context) {
    final body = Padding(
      // Inside a page that already has its margins, only some air above.
      padding: scrollable
          ? const EdgeInsets.fromLTRB(16, 12, 16, 24)
          : const EdgeInsets.only(top: 8, bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (withTitle) ...[
            const SkeletonBox(width: 190, height: 26),
            const SizedBox(height: 10),
            const SkeletonBox(width: 250, height: 13),
            const SizedBox(height: 22),
          ],
          ..._sections(),
        ],
      ),
    );
    return Shimmer(
      child: scrollable
          ? SingleChildScrollView(
              physics: const NeverScrollableScrollPhysics(),
              child: body,
            )
          : body,
    );
  }

  List<Widget> _sections() {
    switch (layout) {
      case SkeletonLayout.home:
        return [
          // The gradient hero, drawn as a tall block.
          const SkeletonBox(width: double.infinity, height: 150, radius: 28),
          const SizedBox(height: 16),
          SkeletonCard(child: _figures(3)),
          const SizedBox(height: 16),
          SkeletonCard(child: _chart()),
          const SizedBox(height: 16),
          SkeletonCard(child: _rows(3)),
        ];
      case SkeletonLayout.list:
        return [
          _tiles(2, 2),
          const SizedBox(height: 22),
          const SkeletonBox(width: 120, height: 14),
          const SizedBox(height: 12),
          SkeletonCard(padding: 6, child: _rows(4)),
          const SizedBox(height: 18),
          const SkeletonBox(width: 140, height: 14),
          const SizedBox(height: 12),
          SkeletonCard(padding: 6, child: _rows(3)),
        ];
      case SkeletonLayout.cards:
        return [
          _tiles(1, 3),
          const SizedBox(height: 18),
          for (var i = 0; i < 4; i++) ...[
            SkeletonCard(child: _progressCard()),
            const SizedBox(height: 12),
          ],
        ];
      case SkeletonLayout.report:
        return [
          _tiles(1, 3),
          const SizedBox(height: 18),
          SkeletonCard(child: _chart()),
          const SizedBox(height: 16),
          SkeletonCard(child: _table(5)),
        ];
      case SkeletonLayout.form:
        return [
          for (var i = 0; i < 3; i++) ...[
            SkeletonCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SkeletonBox(width: 130, height: 14),
                  const SizedBox(height: 16),
                  for (var f = 0; f < 2; f++) ...[
                    const SkeletonBox(
                        width: double.infinity, height: 48, radius: 14),
                    const SizedBox(height: 12),
                  ],
                ],
              ),
            ),
            const SizedBox(height: 14),
          ],
        ];
    }
  }

  /// Small tiles: [rows] lines of [perRow].
  static Widget _tiles(int rows, int perRow) {
    return LayoutBuilder(
      builder: (context, box) {
        const gap = 10.0;
        final width = (box.maxWidth - gap * (perRow - 1)) / perRow;
        return Wrap(
          spacing: gap,
          runSpacing: gap,
          children: [
            for (var i = 0; i < rows * perRow; i++)
              SizedBox(
                width: width,
                child: const SkeletonCard(
                  padding: 12,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          SkeletonBox(height: 26, circle: true),
                          SizedBox(width: 8),
                          Expanded(child: SkeletonBox(height: 11)),
                        ],
                      ),
                      SizedBox(height: 12),
                      SkeletonBox(width: 80, height: 17),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  /// A row of labelled figures, as in "This month".
  static Widget _figures(int count) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SkeletonBox(width: 100, height: 13),
        const SizedBox(height: 16),
        Row(
          children: [
            for (var i = 0; i < count; i++) ...[
              if (i > 0) const SizedBox(width: 14),
              const Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SkeletonBox(width: 60, height: 11),
                    SizedBox(height: 8),
                    SkeletonBox(height: 20),
                  ],
                ),
              ),
            ],
          ],
        ),
      ],
    );
  }

  /// A bar chart's outline: bars of differing heights.
  static Widget _chart() {
    const heights = [46.0, 80.0, 30.0, 104.0, 62.0, 88.0, 40.0, 70.0];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const SkeletonBox(width: 150, height: 13),
        const SizedBox(height: 18),
        SizedBox(
          height: 110,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              for (var i = 0; i < heights.length; i++) ...[
                if (i > 0) const SizedBox(width: 10),
                Expanded(child: SkeletonBox(height: heights[i], radius: 6)),
              ],
            ],
          ),
        ),
      ],
    );
  }

  /// Rows of entries: an icon, two lines of text, an amount.
  static Widget _rows(int count) {
    return Column(
      children: [
        for (var i = 0; i < count; i++)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 11),
            child: Row(
              children: [
                const SkeletonBox(height: 40, circle: true),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SkeletonBox(width: i.isEven ? 140 : 110, height: 13),
                      const SizedBox(height: 8),
                      SkeletonBox(width: i.isEven ? 90 : 120, height: 10),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                const SkeletonBox(width: 64, height: 15),
              ],
            ),
          ),
      ],
    );
  }

  /// A card with a name, a figure and a progress bar, as a budget is.
  static Widget _progressCard() {
    return const Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            SkeletonBox(height: 34, circle: true),
            SizedBox(width: 10),
            Expanded(child: SkeletonBox(height: 14)),
            SizedBox(width: 40),
            SkeletonBox(width: 70, height: 14),
          ],
        ),
        SizedBox(height: 14),
        SkeletonBox(width: double.infinity, height: 8, radius: 99),
        SizedBox(height: 10),
        SkeletonBox(width: 150, height: 10),
      ],
    );
  }

  /// A table: a header line, then striped rows.
  static Widget _table(int count) {
    return Column(
      children: [
        const Row(
          children: [
            Expanded(child: SkeletonBox(height: 12)),
            SizedBox(width: 20),
            SkeletonBox(width: 60, height: 12),
            SizedBox(width: 20),
            SkeletonBox(width: 60, height: 12),
          ],
        ),
        const SizedBox(height: 14),
        for (var i = 0; i < count; i++) ...[
          const Row(
            children: [
              Expanded(child: SkeletonBox(height: 11)),
              SizedBox(width: 20),
              SkeletonBox(width: 60, height: 11),
              SizedBox(width: 20),
              SkeletonBox(width: 60, height: 11),
            ],
          ),
          const SizedBox(height: 12),
        ],
      ],
    );
  }
}
