// A small, dependency-free CSV reader for bank statements.
//
// Handles quoted fields, doubled quotes, line breaks inside quotes, a UTF-8
// byte order mark, \r\n line endings, and comma, semicolon, tab or pipe
// delimiters.

/// Guesses the delimiter from the first lines of [text]. Commas inside quoted
/// fields are ignored. Falls back to a comma.
String detectCsvDelimiter(String text) {
  const candidates = [',', ';', '\t', '|'];
  final counts = {for (final c in candidates) c: <int>[]};

  var inQuotes = false;
  var lineCounts = {for (final c in candidates) c: 0};
  var lines = 0;
  for (var i = 0; i < text.length && lines < 30; i++) {
    final ch = text[i];
    if (ch == '"') {
      inQuotes = !inQuotes;
    } else if (!inQuotes && (ch == '\n' || ch == '\r')) {
      if (ch == '\r' && i + 1 < text.length && text[i + 1] == '\n') i++;
      for (final c in candidates) {
        counts[c]!.add(lineCounts[c]!);
      }
      lineCounts = {for (final c in candidates) c: 0};
      lines++;
    } else if (!inQuotes && lineCounts.containsKey(ch)) {
      lineCounts[ch] = lineCounts[ch]! + 1;
    }
  }

  if (lines < 30 && lineCounts.values.any((n) => n > 0)) {
    for (final c in candidates) {
      counts[c]!.add(lineCounts[c]!);
    }
  }

  var best = ',';
  var bestScore = 0;
  for (final c in candidates) {
    // Prefer the delimiter that appears on the most lines, then most often.
    final perLine = counts[c]!.where((n) => n > 0).toList();
    if (perLine.isEmpty) continue;
    final score = perLine.length * 1000 + perLine.reduce((a, b) => a > b ? a : b);
    if (score > bestScore) {
      best = c;
      bestScore = score;
    }
  }
  return best;
}

/// Parses [text] into rows of trimmed cells. Completely empty lines are
/// dropped.
List<List<String>> parseCsv(String text, {String? delimiter}) {
  var source = text;
  if (source.startsWith('﻿')) source = source.substring(1);
  final sep = delimiter ?? detectCsvDelimiter(source);

  final rows = <List<String>>[];
  var row = <String>[];
  final cell = StringBuffer();
  var inQuotes = false;
  var cellWasQuoted = false;

  void endCell() {
    row.add(cellWasQuoted ? cell.toString() : cell.toString().trim());
    cell.clear();
    cellWasQuoted = false;
  }

  void endRow() {
    endCell();
    if (row.any((value) => value.trim().isNotEmpty)) {
      rows.add(row.map((value) => value.trim()).toList());
    }
    row = <String>[];
  }

  for (var i = 0; i < source.length; i++) {
    final ch = source[i];
    if (inQuotes) {
      if (ch == '"') {
        if (i + 1 < source.length && source[i + 1] == '"') {
          cell.write('"');
          i++;
        } else {
          inQuotes = false;
        }
      } else {
        cell.write(ch);
      }
      continue;
    }

    if (ch == '"' && cell.toString().trim().isEmpty) {
      inQuotes = true;
      cellWasQuoted = true;
      cell.clear();
    } else if (ch == sep) {
      endCell();
    } else if (ch == '\n' || ch == '\r') {
      if (ch == '\r' && i + 1 < source.length && source[i + 1] == '\n') i++;
      endRow();
    } else {
      cell.write(ch);
    }
  }
  if (cell.isNotEmpty || row.isNotEmpty || cellWasQuoted) endRow();
  return rows;
}
