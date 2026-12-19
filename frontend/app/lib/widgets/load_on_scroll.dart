import 'package:material_ui/material_ui.dart';

/// Loads the next part of a long list before the person reaches the end of
/// it, so there is no "Load more" button: wrap the scrolling list in this,
/// and [onNearEnd] is called whenever its end is less than [ahead] pixels
/// away (about a screenful by default).
///
/// It is called while scrolling, and also when the list changes size: if a
/// page (or a filter) leaves too little to scroll, the next part still
/// loads. [onNearEnd] receives whether the person was scrolling at the time,
/// so a caller can stop filling on its own after a while.
///
/// The caller decides what "next" means (fetch a page, or show more rows
/// already loaded) and must ignore a call while one is already running.
class LoadOnScroll extends StatelessWidget {
  const LoadOnScroll({
    super.key,
    required this.child,
    required this.onNearEnd,
    this.enabled = true,
    this.ahead = 900,
  });

  final Widget child;
  final void Function(bool scrolling) onNearEnd;
  final bool enabled;
  final double ahead;

  bool _handle(ScrollMetrics metrics, bool scrolling) {
    if (enabled &&
        metrics.axis == Axis.vertical &&
        metrics.extentAfter < ahead) {
      onNearEnd(scrolling);
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (n) => n.depth == 0 && _handle(n.metrics, false),
      child: NotificationListener<ScrollUpdateNotification>(
        onNotification: (n) => n.depth == 0 && _handle(n.metrics, true),
        child: child,
      ),
    );
  }
}
