import 'package:flutter_test/flutter_test.dart';
import 'package:family_finance/models/html_table.dart';
import 'package:family_finance/models/statement_import.dart';

void main() {
  test('reads cells from an HTML table saved as .xls', () {
    const html = '''
<html><body><table>
<tr><td colspan="2">Account Statement</td></tr>
<tr><th>Value Date</th><th>Transaction Remarks</th><th>Withdrawal Amount (INR )</th><th>Deposit Amount (INR )</th></tr>
<tr><td>01/12/2026</td><td>UPI/Swiggy &amp; Co<br/>Food</td><td>450.00</td><td>&nbsp;</td></tr>
<tr><td>02/12/2026</td><td>SALARY</td><td></td><td>50,000.00</td></tr>
<tr><td> </td><td></td></tr>
</table></body></html>''';
    final rows = parseHtmlTableRows(html);
    expect(rows.length, 4);
    expect(rows[2][1], 'UPI/Swiggy & Co Food');
    expect(rows[2][3], '');
    expect(rows[3][3], '50,000.00');
    expect(detectStatementHeader(rows), isNotNull);
  });

  test('returns nothing when there is no table', () {
    expect(parseHtmlTableRows('plain text'), isEmpty);
  });
}
