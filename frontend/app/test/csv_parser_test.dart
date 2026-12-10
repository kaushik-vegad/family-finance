import 'package:flutter_test/flutter_test.dart';
import 'package:family_finance/models/csv_parser.dart';

void main() {
  test('plain rows', () {
    expect(parseCsv('a,b,c\n1,2,3\n'), [
      ['a', 'b', 'c'],
      ['1', '2', '3'],
    ]);
  });

  test('quoted fields keep commas, quotes and line breaks', () {
    final rows = parseCsv('Date,Narration,Amt\n'
        '01/12/2026,"UPI, ""SWIGGY""\nOrder 4",1,250.00\n'
        '02/12/2026,"x","1,250.00"\n');
    expect(rows[1][1], 'UPI, "SWIGGY"\nOrder 4');
    expect(rows[2][2], '1,250.00');
  });

  test('BOM, CRLF and blank lines', () {
    final rows = parseCsv('﻿a,b\r\n\r\n1,2\r\n');
    expect(rows, [
      ['a', 'b'],
      ['1', '2'],
    ]);
  });

  test('detects semicolon and tab delimiters', () {
    expect(detectCsvDelimiter('a;b;c\n1;2;3\n'), ';');
    expect(detectCsvDelimiter('a\tb\tc\n1\t2\t3\n'), '\t');
    expect(parseCsv('a;b\n1;2'), [
      ['a', 'b'],
      ['1', '2'],
    ]);
  });

  test('commas inside quotes do not decide the delimiter', () {
    expect(detectCsvDelimiter('"a,b,c";"d,e"\n"1,2";"3"\n'), ';');
  });

  test('a last row without a newline is kept; single column file', () {
    expect(parseCsv('a,b\n1,2'), [
      ['a', 'b'],
      ['1', '2'],
    ]);
    expect(parseCsv('hello'), [
      ['hello']
    ]);
  });

  test('empty text', () {
    expect(parseCsv(''), isEmpty);
  });
}
