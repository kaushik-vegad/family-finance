import 'dart:convert';

import 'package:family_finance/services/report_export.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('csv cells are quoted and quotes doubled', () {
    expect(csvCell('D-Mart "Big" bill'), '"D-Mart ""Big"" bill"');
    expect(csvCell(null), '""');
  });

  test('csv has a byte-order mark and Windows line ends', () {
    final bytes = csvBytes([
      ['Date', 'Amount'],
      ['2026-12-19', '412.00'],
    ]);
    expect(bytes.take(3), [0xEF, 0xBB, 0xBF]);
    expect(utf8.decode(bytes.skip(3).toList()),
        '"Date","Amount"\r\n"2026-12-19","412.00"');
  });

  test('file names keep only safe characters', () {
    expect(
        exportFileName('Cash flow', DateTime(2026, 12, 1), DateTime(2026, 12, 19)),
        'Cash flow 1 Dec 2026 - 19 Dec 2026');
    expect(exportFileName('Spend & more', DateTime(2026, 1, 1), DateTime(2026, 1, 2)),
        'Spend  more 1 Jan 2026 - 2 Jan 2026');
  });

  test('pdf amounts use Indian grouping', () {
    expect(pdfMoney(11476507), 'Rs 1,14,765.07');
    expect(pdfMoney(-528800), '-Rs 5,288.00');
  });

  test('the pdf report builds', () async {
    final bytes = await cashFlowPdf(
      workspace: 'Personal',
      periodLabel: '1 Dec 2026 - 19 Dec 2026',
      incomeMinor: 9861069,
      expensesMinor: 11476507,
      bars: const [PdfBar('1', 100, 200), PdfBar('2', 0, 50)],
      expenseCategories: const [('Groceries', 842000), ('Food', 396000)],
      incomeCategories: const [('Salary', 8500000)],
      entryCount: 58,
    );
    expect(String.fromCharCodes(bytes.take(5)), '%PDF-');
  });
}
