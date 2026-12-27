import 'package:material_ui/material_ui.dart';

import '../models/card_emi.dart';
import '../models/csv_parser.dart';
import '../models/loan_file.dart';
import 'document_picker.dart';

/// A loan read from a file or a photo.
class LoanReading {
  const LoanReading(
      {required this.source,
      required this.loan,
      required this.cardEmis,
      this.cardProblem,
      this.recognised = false});

  /// The file's name, or "your photo".
  final String source;
  final LoanFile loan;

  /// Card EMIs in the layout of a bank's own page; several can be together.
  final List<BankEmi> cardEmis;

  /// What is wrong with a card EMI table that was only partly there.
  final String? cardProblem;

  /// Read from a picture, so a digit can be wrong.
  final bool recognised;

  bool get found => cardEmis.isNotEmpty || loan.problem == null;
}

LoanReading _read(String source,
    {String? text, List<List<String>>? rows, bool recognised = false}) {
  final today = DateTime.now();
  final all = text ??
      [
        for (final row in rows!)
          row.where((c) => c.trim().isNotEmpty).join('\n'),
      ].join('\n');
  // A text file can also be separated by tabs or commas.
  var loan = rows != null
      ? readLoanRows(rows, today: today)
      : readLoanText(all, today: today);
  if (rows == null && loan.months.isEmpty) {
    final asTable = readLoanRows(parseCsv(all), today: today);
    if (asTable.months.isNotEmpty) loan = asTable;
  }
  final emis = parseBankEmis(all);
  return LoanReading(
    source: source,
    loan: loan,
    recognised: recognised,
    cardEmis: [
      for (final emi in emis)
        if (emi.problem == null) emi,
    ],
    cardProblem: emis
        .where((e) => e.problem != null && e.months.isNotEmpty)
        .firstOrNull
        ?.problem,
  );
}

/// Takes a photo of a schedule or statement and reads it.
Future<LoanReading?> photographLoan() => photographDocument(_read);

/// Lets the person choose a schedule or statement and reads the loan in it.
/// See [pickDocument].
Future<LoanReading?> pickLoanFile(BuildContext context) =>
    pickDocument(context, read: _read, found: (reading) => reading.found);
