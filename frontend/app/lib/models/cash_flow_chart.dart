// The bars of the Cash flow chart: one per day for a month or less, one per
// week for up to about three months, one per month beyond that.
//
// Pure Dart so it can be unit tested.

enum FlowStep { day, week, month }

/// One bar: money in and out between [start] and [end] (both inclusive).
class FlowBucket {
  FlowBucket(this.start, this.end);

  final DateTime start;
  final DateTime end;
  int income = 0;
  int expenses = 0;

  /// After today: drawn empty, not as zero spending.
  bool future = false;
}

/// How finely to split a period of [start]..[end].
FlowStep flowStepFor(DateTime start, DateTime end) {
  final days = DateTime(end.year, end.month, end.day)
          .difference(DateTime(start.year, start.month, start.day))
          .inDays +
      1;
  if (days <= 31) return FlowStep.day;
  if (days <= 98) return FlowStep.week;
  return FlowStep.month;
}

DateTime _day(DateTime d) => DateTime(d.year, d.month, d.day);

/// The bars for [start]..[end]. A period that is a whole calendar month so
/// far (the 1st up to today) runs on to the month's last day, with the days
/// after [today] marked [FlowBucket.future], so the chart shows the month.
/// [rows] are (date, isIncome, amount); rows outside the period are ignored.
List<FlowBucket> flowBuckets({
  required DateTime start,
  required DateTime end,
  required DateTime today,
  required Iterable<(DateTime, bool, int)> rows,
}) {
  final first = _day(start);
  var last = _day(end);
  final now = _day(today);
  final step = flowStepFor(first, last);

  if (step == FlowStep.day &&
      first.day == 1 &&
      first.year == last.year &&
      first.month == last.month) {
    last = DateTime(first.year, first.month + 1, 0);
  }

  final buckets = <FlowBucket>[];
  switch (step) {
    case FlowStep.day:
      for (var d = first; !d.isAfter(last); d = DateTime(d.year, d.month, d.day + 1)) {
        buckets.add(FlowBucket(d, d));
      }
    case FlowStep.week:
      // Weeks run Monday to Sunday, cut at the ends of the period.
      var d = first;
      while (!d.isAfter(last)) {
        var sunday = DateTime(d.year, d.month, d.day + (7 - d.weekday));
        if (sunday.isAfter(last)) sunday = last;
        buckets.add(FlowBucket(d, sunday));
        d = DateTime(sunday.year, sunday.month, sunday.day + 1);
      }
    case FlowStep.month:
      var d = first;
      while (!d.isAfter(last)) {
        var monthEnd = DateTime(d.year, d.month + 1, 0);
        if (monthEnd.isAfter(last)) monthEnd = last;
        buckets.add(FlowBucket(d, monthEnd));
        d = DateTime(d.year, d.month + 1, 1);
      }
  }

  for (final bucket in buckets) {
    bucket.future = bucket.start.isAfter(now);
  }

  for (final (date, isIncome, amount) in rows) {
    final d = _day(date);
    if (d.isBefore(first) || d.isAfter(last)) continue;
    // Buckets are in order; a binary search keeps long periods quick.
    var lo = 0, hi = buckets.length - 1;
    while (lo < hi) {
      final mid = (lo + hi) ~/ 2;
      if (buckets[mid].end.isBefore(d)) {
        lo = mid + 1;
      } else {
        hi = mid;
      }
    }
    if (isIncome) {
      buckets[lo].income += amount;
    } else {
      buckets[lo].expenses += amount;
    }
  }
  return buckets;
}

/// The bar with the most spending, or null when nothing was spent.
FlowBucket? busiestBucket(List<FlowBucket> buckets) {
  FlowBucket? best;
  for (final bucket in buckets) {
    if (bucket.expenses > 0 &&
        (best == null || bucket.expenses > best.expenses)) {
      best = bucket;
    }
  }
  return best;
}
