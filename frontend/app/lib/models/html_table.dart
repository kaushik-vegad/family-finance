// Some banks save an "Excel" statement that is really an HTML table with an
// .xls name. This reads the cells of such a file as plain rows of text.

String _cleanCell(String raw) {
  var text = raw
      .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), ' ')
      .replaceAll(RegExp(r'<[^>]*>'), '');
  text = text
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&amp;', '&')
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&#39;', "'");
  text = text.replaceAllMapped(RegExp(r'&#(\d+);'), (m) {
    final code = int.tryParse(m[1]!);
    return code == null || code > 0x10FFFF ? '' : String.fromCharCode(code);
  });
  return text.replaceAll(RegExp(r'\s+'), ' ').trim();
}

/// Rows of cell text from every `<tr>` in [html]. Rows with no text are
/// dropped. `colspan` is ignored.
List<List<String>> parseHtmlTableRows(String html) {
  final rowPattern =
      RegExp(r'<tr\b[^>]*>(.*?)</tr\s*>', caseSensitive: false, dotAll: true);
  final cellPattern =
      RegExp(r'<t[dh]\b[^>]*>(.*?)</t[dh]\s*>', caseSensitive: false, dotAll: true);

  final rows = <List<String>>[];
  for (final row in rowPattern.allMatches(html)) {
    final cells = [
      for (final cell in cellPattern.allMatches(row[1]!)) _cleanCell(cell[1]!),
    ];
    if (cells.any((value) => value.isNotEmpty)) rows.add(cells);
  }
  return rows;
}
