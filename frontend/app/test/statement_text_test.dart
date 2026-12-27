import 'package:family_finance/models/statement_import.dart';
import 'package:family_finance/models/statement_text.dart';
import 'package:flutter_test/flutter_test.dart';

final _today = DateTime(2026, 12, 27);

List<ImportRow> _read(String text, {bool card = false}) {
  final found = readStatementText(text, today: _today, isCreditCard: card);
  final header = detectStatementHeader(found.rows)!;
  return parseStatementRows(found.rows, header.rowIndex,
      guessMapping(found.rows, header, isCreditCard: card));
}

String _line(ImportRow r) => '${r.date!.day}/${r.date!.month}/${r.date!.year} '
    '${r.moneyOut ? 'out' : 'in'} ${r.amountMinor} ${r.description}';

void main() {
  test('a bank PDF: the balance says what went in and out', () {
    final rows = _read('''
ANY BANK LTD Page 1 of 2
Statement of account 01/11/2026 to 30/11/2026
Date Narration Chq./Ref.No. Value Dt Withdrawal Amt. Deposit Amt. Closing Balance
Opening Balance 10,000.00
02/11/26 UPI-CORNER STORE-Q12@ybl-0000431 02/11/26 250.00 9,750.00
PAYMENT FROM PHONE
05/11/26 NEFT CR-ACME LTD-NOVEMBER 0000000123456789 05/11/26 50,000.00 59,750.00
07/11/26 ATW-SELF 07/11/26 2,000.00 57,750.00
This is a computer generated statement
Page 2 of 2
09/11/26 INTEREST 09/11/26 12.50 57,762.50
Closing Balance 57,762.50
''');
    expect(rows.map(_line).toList(), [
      '2/11/2026 out 25000 UPI-CORNER STORE-Q12@ybl-0000431 PAYMENT FROM PHONE',
      '5/11/2026 in 5000000 NEFT CR-ACME LTD-NOVEMBER 0000000123456789',
      '7/11/2026 out 200000 ATW-SELF',
      '9/11/2026 in 1250 INTEREST',
    ]);
    expect(rows.every((r) => r.isValid), true);
    expect(rows.last.balanceMinor, 5776250);
  });

  test('newest first, numbered, with both columns printed', () {
    const text = '''
S No. Date Transaction Remarks Withdrawal Deposit Balance
1 12-Nov-2026 UPI/SHOP 300.00 0.00 9,200.00
2 10-Nov-2026 IMPS/FRIEND 0.00 500.00 9,500.00
3 08-Nov-2026 BILL 1,000.00 0.00 9,000.00
''';
    expect(_read(text).map(_line).toList(), [
      '12/11/2026 out 30000 UPI/SHOP',
      '10/11/2026 in 50000 IMPS/FRIEND',
      '8/11/2026 out 100000 BILL',
    ]);
    expect(readStatementText(text, today: _today).unsure, 0);
  });

  test('a card PDF: purchases, a payment, and one in dollars', () {
    final rows = _read('''
Credit Card Statement Date 20 Nov, 2026
Total Amount Due 12,345.00
03/11/2026 GROCERY MART MUMBAI 1,234.00
05 Nov BOOK SHOP 499.00
08/11/2026 AIRLINE SITE USD 20.00 1,700.00
10/11/2026 PAYMENT RECEIVED 5,000.00 Cr
12/11/2026 REFUND SHOE STORE 899.00 C
''', card: true);
    expect(rows.map(_line).toList(), [
      '3/11/2026 out 123400 GROCERY MART MUMBAI',
      '5/11/2026 out 49900 BOOK SHOP',
      '8/11/2026 out 170000 AIRLINE SITE USD',
      '10/11/2026 in 500000 PAYMENT RECEIVED',
      '12/11/2026 in 89900 REFUND SHOE STORE',
    ]);
  });

  test('an amount on the line below its date', () {
    final rows = _read('''
01/11/2026
UPI/CORNER STORE/12345
150.00 Dr 9,850.00 Cr
03/11/2026
SALARY
40,000.00 Cr 49,850.00 Cr
''');
    expect(rows.map(_line).toList(), [
      '1/11/2026 out 15000 UPI/CORNER STORE/12345',
      '3/11/2026 in 4000000 SALARY',
    ]);
  });

  test('what cannot be told is counted, not hidden', () {
    final found = readStatementText('''
01/11/2026 SOMEONE 150.00 9,850.00
02/11/2026 SOMEONE ELSE 100.00 9,950.00
''', today: _today);
    expect(found.count, 2);
    expect(found.unsure, 1); // nothing before the first line to compare with
  });

  test('a letter with dates and amounts is not a statement', () {
    expect(readStatementText('Hello\nYour bill is ready.', today: _today).found,
        false);
  });

  // The cases behind "No amount found" in Excel and CSV files.
  List<ImportRow> table(List<List<String>> rows) {
    final header = detectStatementHeader(rows)!;
    return parseStatementRows(
        rows, header.rowIndex, guessMapping(rows, header));
  }

  test('Dr Amount and Cr Amount are two columns', () {
    final rows = table([
      ['Txn Date', 'Description', 'Dr Amount', 'Cr Amount', 'Balance'],
      ['01/11/2026', 'Shop', '100.00', '', '900.00'],
      ['02/11/2026', 'Salary', '', '500.00', '1400.00'],
    ]);
    expect(rows.map(_line).toList(),
        ['1/11/2026 out 10000 Shop', '2/11/2026 in 50000 Salary']);
  });

  test('ways banks write an amount', () {
    ParsedAmount? p(String s) => parseStatementAmount(s);
    expect(p('500.00 (Dr)')!.marker, 'dr');
    expect(p('1,500.00(Cr)')!.marker, 'cr');
    expect(p('1,234.00 C')!.marker, 'cr');
    expect(p('1,234.00D')!.minor, 123400);
    expect(p('` 1,234.00')!.minor, 123400);
    expect(p("'99.50")!.minor, 9950);
    expect(p('500/-')!.minor, 50000);
    expect(p('\u2212250.00')!.negative, true);
    expect(p('250.00 +')!.minor, 25000);
    expect(p('(250.00)')!.negative, true);
    expect(p('ABC'), null);
    expect(p('12/11/2026'), null);
  });

  test('rupees are used, not the foreign amount', () {
    final c = guessColumns(
        ['Date', 'Details', 'Amount in Foreign Currency', 'Amount (INR)']);
    expect(c.amount, 3);
    expect(guessColumns(['Date', 'Narration', 'Debit/Credit Amount']).amount, 2);
  });

  test('a row pushed sideways is found by its balance', () {
    final rows = table([
      ['Date', 'Narration', 'Withdrawal', 'Deposit', 'Balance', ''],
      ['01/11/2026', 'Shop', '100.00', '', '900.00', ''],
      ['02/11/2026', 'Moved', '', '', '850.00', '50.00'],
      ['03/11/2026', 'Memo only', '', '', '850.00', ''],
      ['04/11/2026', 'Nil charge', '0.00', '0.00', '850.00', ''],
    ]);
    expect(_line(rows[1]), '2/11/2026 out 5000 Moved');
    expect(rows[2].error, 'No amount found');
    expect(rows.length, 3);
  });

  test('one entry over several rows', () {
    final rows = table([
      ['Date', 'Narration', 'Debit', 'Credit', 'Balance'],
      ['01/11/2026', 'UPI/CORNER', '100.00', '', '900.00'],
      ['', 'STORE/PAYMENT', '', '', ''],
      ['02/11/2026', 'NEFT/ACME', '', '', ''],
      ['', 'NOVEMBER', '', '500.00', '1400.00'],
      ['', 'This is a computer generated statement', '', '', ''],
    ]);
    expect(rows.map(_line).toList(), [
      '1/11/2026 out 10000 UPI/CORNER STORE/PAYMENT',
      '2/11/2026 in 50000 NEFT/ACME NOVEMBER',
    ]);
  });
}
