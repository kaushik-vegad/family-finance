import 'dart:convert';
import 'dart:typed_data';

import 'package:excel_plus/excel_plus.dart';

import '../models/csv_parser.dart';
import '../models/html_table.dart';
import '../models/statement_import.dart';

bool _isOle(Uint8List bytes) =>
    bytes.length > 8 &&
    bytes[0] == 0xD0 &&
    bytes[1] == 0xCF &&
    bytes[2] == 0x11 &&
    bytes[3] == 0xE0;

bool _isZip(Uint8List bytes) =>
    bytes.length > 4 && bytes[0] == 0x50 && bytes[1] == 0x4B;

String _decodeText(Uint8List bytes) {
  // UTF-16 little endian with a byte order mark (some banks export this).
  if (bytes.length > 2 && bytes[0] == 0xFF && bytes[1] == 0xFE) {
    final units = <int>[];
    for (var i = 2; i + 1 < bytes.length; i += 2) {
      units.add(bytes[i] | (bytes[i + 1] << 8));
    }
    return String.fromCharCodes(units);
  }
  return utf8.decode(bytes, allowMalformed: true);
}

String _two(int value) => value.toString().padLeft(2, '0');

String _cellText(Data? cell) {
  if (cell == null) return '';
  final value = cell.value;
  if (value == null) return '';
  // Real date cells become 2026-12-01, which has no day/month ambiguity.
  if (value is DateCellValue) {
    return '${value.year.toString().padLeft(4, '0')}-${_two(value.month)}-${_two(value.day)}';
  }
  if (value is DateTimeCellValue) {
    return '${value.year.toString().padLeft(4, '0')}-${_two(value.month)}-${_two(value.day)}';
  }
  return cell.displayText.trim();
}

List<List<String>> _readWorkbook(Uint8List bytes) {
  final Excel book;
  try {
    book = Excel.decodeBytes(bytes);
  } catch (_) {
    throw const FormatException(
      'Could not read this Excel file. Open it in Excel or Google Sheets, '
      'save it as CSV, and choose that file instead.',
    );
  }

  List<List<String>>? largest;
  for (final name in book.tables.keys) {
    final sheet = book.tables[name];
    if (sheet == null) continue;
    final rows = <List<String>>[];
    for (final row in sheet.rows) {
      final cells = [for (final cell in row) _cellText(cell)];
      if (cells.any((value) => value.isNotEmpty)) rows.add(cells);
    }
    if (rows.isEmpty) continue;
    // Prefer the sheet that holds a statement table.
    if (detectStatementHeader(rows) != null) return rows;
    if (largest == null || rows.length > largest.length) largest = rows;
  }
  if (largest == null) {
    throw const FormatException('That workbook has no data in it.');
  }
  return largest;
}

/// Reads a statement of any common kind into rows of text: CSV, text with
/// another delimiter, an Excel .xlsx or .xls workbook, or an HTML table that
/// a bank has named .xls. Throws a [FormatException] with a plain message.
List<List<String>> readStatementFile(Uint8List bytes, String fileName) {
  if (_isOle(bytes) || _isZip(bytes)) return _readWorkbook(bytes);

  final text = _decodeText(bytes);
  if (RegExp(r'<table', caseSensitive: false).hasMatch(text)) {
    final rows = parseHtmlTableRows(text);
    if (rows.isNotEmpty) return rows;
  }
  return parseCsv(text);
}
