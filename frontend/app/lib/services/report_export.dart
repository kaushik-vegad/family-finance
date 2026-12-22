// Downloads: a CSV of entries and the Cash flow PDF report, saved where the
// person chooses (the system "Save to" picker on Android, a download on the
// web). The old way saved into the app's private folder on Android, where
// nobody could find the file.

import 'dart:convert';
import 'dart:typed_data';

import 'package:file_saver/file_saver.dart';
import 'package:intl/intl.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import 'app_lock_service.dart';

/// One cell of a CSV file, always quoted.
String csvCell(Object? value) {
  final text = value?.toString() ?? '';
  return '"${text.replaceAll('"', '""')}"';
}

/// A CSV file from [rows] (the first is the header), with a byte-order mark
/// so Excel reads ₹ and Indian names correctly.
Uint8List csvBytes(List<List<Object?>> rows) {
  final text = rows.map((row) => row.map(csvCell).join(',')).join('\r\n');
  return Uint8List.fromList(utf8.encode('\uFEFF$text'));
}

/// A file name such as "Cash flow 1 Dec 2026 - 19 Dec 2026": letters,
/// digits, spaces, dots and dashes only.
String exportFileName(String title, DateTime start, DateTime end) {
  final f = DateFormat('d MMM yyyy');
  final name = '$title ${f.format(start)} - ${f.format(end)}';
  return name.replaceAll(RegExp(r'[^A-Za-z0-9 ._-]'), '');
}

/// Asks where to save [bytes] and saves it there. Returns false when the
/// person cancelled.
Future<bool> saveExport({
  required String name,
  required Uint8List bytes,
  required String extension,
  required String mime,
}) async {
  // The save dialog pauses the app; that is not leaving it.
  final path = await AppLockService.instance.whilePicking(
    () => FileSaver.instance.saveAs(
      name: name,
      bytes: bytes,
      fileExtension: extension,
      mimeType: MimeType.custom,
      customMimeType: mime,
    ),
  );
  return path != null && path.isNotEmpty;
}

/// Indian-style amounts for the PDF: "Rs 1,14,765.07". The PDF's built-in
/// font has no ₹ sign.
String pdfMoney(int minor) {
  final sign = minor < 0 ? '-' : '';
  final value = NumberFormat.currency(
          locale: 'en_IN', symbol: '', decimalDigits: 2)
      .format(minor.abs() / 100)
      .trim();
  return '${sign}Rs $value';
}

/// One bar of the PDF chart.
class PdfBar {
  const PdfBar(this.label, this.income, this.expenses);
  final String label;
  final int income;
  final int expenses;
}

/// The Cash flow report as a PDF: totals, the chart, and spending and income
/// by category.
Future<Uint8List> cashFlowPdf({
  required String workspace,
  required String periodLabel,
  required int incomeMinor,
  required int expensesMinor,
  required List<PdfBar> bars,
  required List<(String, int)> expenseCategories,
  required List<(String, int)> incomeCategories,
  required int entryCount,
}) async {
  const ink = PdfColor.fromInt(0xFF1B1840);
  const soft = PdfColor.fromInt(0xFF4B4A74);
  const green = PdfColor.fromInt(0xFF15803D);
  const pink = PdfColor.fromInt(0xFFC026A3);
  const violet = PdfColor.fromInt(0xFF6D28D9);
  const line = PdfColor.fromInt(0xFFE6E5F6);

  final net = incomeMinor - expensesMinor;
  final maxBar = bars.fold<int>(
      1,
      (m, b) => [m, b.income, b.expenses].reduce((a, c) => a > c ? a : c));

  pw.Widget tile(String label, String value, PdfColor color) => pw.Expanded(
        child: pw.Container(
          padding: const pw.EdgeInsets.all(10),
          decoration: pw.BoxDecoration(
            border: pw.Border.all(color: line),
            borderRadius: pw.BorderRadius.circular(8),
          ),
          child: pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Text(label,
                  style: const pw.TextStyle(fontSize: 9, color: soft)),
              pw.SizedBox(height: 3),
              pw.Text(value,
                  style: pw.TextStyle(
                      fontSize: 13,
                      fontWeight: pw.FontWeight.bold,
                      color: color)),
            ],
          ),
        ),
      );

  pw.Widget categories(String title, List<(String, int)> items, int total,
      PdfColor color) {
    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Text(title,
            style: pw.TextStyle(
                fontSize: 12, fontWeight: pw.FontWeight.bold, color: ink)),
        pw.SizedBox(height: 6),
        if (items.isEmpty)
          pw.Text('Nothing in this period.',
              style: const pw.TextStyle(fontSize: 9, color: soft)),
        for (final (name, amount) in items)
          pw.Padding(
            padding: const pw.EdgeInsets.only(bottom: 5),
            child: pw.Row(children: [
              pw.Expanded(
                  child: pw.Text(name,
                      style: const pw.TextStyle(fontSize: 10, color: ink))),
              pw.Container(
                width: 70,
                height: 5,
                color: line,
                alignment: pw.Alignment.centerLeft,
                child: pw.Container(
                  width: total <= 0 ? 0 : 70 * amount / total,
                  height: 5,
                  color: color,
                ),
              ),
              pw.SizedBox(
                width: 46,
                child: pw.Text(
                    total <= 0
                        ? ''
                        : '${(amount * 100 / total).toStringAsFixed(0)}%',
                    textAlign: pw.TextAlign.right,
                    style: const pw.TextStyle(fontSize: 9, color: soft)),
              ),
              pw.SizedBox(
                width: 90,
                child: pw.Text(pdfMoney(amount),
                    textAlign: pw.TextAlign.right,
                    style: const pw.TextStyle(fontSize: 10, color: ink)),
              ),
            ]),
          ),
      ],
    );
  }

  final doc = pw.Document(title: 'Cash flow · $periodLabel');
  doc.addPage(pw.MultiPage(
    pageFormat: PdfPageFormat.a4,
    margin: const pw.EdgeInsets.all(36),
    build: (context) => [
      pw.Text('Cash flow',
          style: pw.TextStyle(
              fontSize: 22, fontWeight: pw.FontWeight.bold, color: ink)),
      pw.Text('$workspace · $periodLabel · $entryCount entries',
          style: const pw.TextStyle(fontSize: 10, color: soft)),
      pw.SizedBox(height: 16),
      pw.Row(children: [
        tile('Income', pdfMoney(incomeMinor), green),
        pw.SizedBox(width: 8),
        tile('Spent', pdfMoney(expensesMinor), pink),
        pw.SizedBox(width: 8),
        tile(net < 0 ? 'Short by' : 'Saved', pdfMoney(net.abs()),
            net < 0 ? pink : green),
      ]),
      pw.SizedBox(height: 18),
      if (bars.isNotEmpty) ...[
        pw.Text('Income and spending',
            style: pw.TextStyle(
                fontSize: 12, fontWeight: pw.FontWeight.bold, color: ink)),
        pw.SizedBox(height: 8),
        pw.Container(
          height: 120,
          decoration: const pw.BoxDecoration(
              border: pw.Border(bottom: pw.BorderSide(color: line))),
          child: pw.Row(
            crossAxisAlignment: pw.CrossAxisAlignment.end,
            children: [
              for (final bar in bars)
                pw.Expanded(
                  child: pw.Row(
                    mainAxisAlignment: pw.MainAxisAlignment.center,
                    crossAxisAlignment: pw.CrossAxisAlignment.end,
                    children: [
                      pw.Container(
                          width: bars.length > 16 ? 3 : 7,
                          height: 115 * bar.income / maxBar,
                          color: green),
                      pw.SizedBox(width: 1),
                      pw.Container(
                          width: bars.length > 16 ? 3 : 7,
                          height: 115 * bar.expenses / maxBar,
                          color: pink),
                    ],
                  ),
                ),
            ],
          ),
        ),
        pw.SizedBox(height: 3),
        pw.Row(children: [
          for (var i = 0; i < bars.length; i++)
            pw.Expanded(
              child: pw.Text(
                bars.length <= 16 || i % 7 == 0 || i == bars.length - 1
                    ? bars[i].label
                    : '',
                textAlign: pw.TextAlign.center,
                style: const pw.TextStyle(fontSize: 7, color: soft),
              ),
            ),
        ]),
        pw.SizedBox(height: 18),
      ],
      categories('Where it went', expenseCategories, expensesMinor, pink),
      pw.SizedBox(height: 14),
      categories('Where it came from', incomeCategories, incomeMinor, green),
      pw.SizedBox(height: 18),
      pw.Text(
        'Transfers between your own accounts, reversed entries and the '
        'entries they cancel are not counted. Made with Family Finance on '
        '${DateFormat('d MMM yyyy').format(DateTime.now())}.',
        style: const pw.TextStyle(fontSize: 8, color: violet),
      ),
    ],
  ));
  return doc.save();
}
