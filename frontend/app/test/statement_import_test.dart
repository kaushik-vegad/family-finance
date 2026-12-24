import 'package:flutter_test/flutter_test.dart';
import 'package:family_finance/models/csv_parser.dart';
import 'package:family_finance/models/statement_import.dart';

List<ImportRow> load(String csv, {bool card = false}) {
  final rows = parseCsv(csv);
  final header = detectStatementHeader(rows)!;
  final mapping = guessMapping(rows, header, isCreditCard: card);
  return parseStatementRows(rows, header.rowIndex, mapping);
}

void main() {
  group('amounts', () {
    int? minor(String s) => parseStatementAmount(s)?.minor;

    test('Indian grouping, symbols and decimals', () {
      expect(minor('1,23,456.78'), 12345678);
      expect(minor('Rs. 500'), 50000);
      expect(minor('₹1,000'), 100000);
      expect(minor('INR 12.5'), 1250);
      expect(minor('.5'), 50);
      expect(minor('7'), 700);
      expect(minor('0.00'), 0);
    });

    test('rounds a third decimal half up, never uses floats', () {
      expect(minor('10.005'), 1001);
      expect(minor('10.004'), 1000);
      expect(minor('1234567890.99'), 123456789099);
    });

    test('signs and markers', () {
      expect(parseStatementAmount('-99.5')!.negative, isTrue);
      expect(parseStatementAmount('(250.00)')!.negative, isTrue);
      expect(parseStatementAmount('250.00-')!.negative, isTrue);
      expect(parseStatementAmount('1,200.00 Cr')!.marker, 'cr');
      expect(parseStatementAmount('1,200.00 Cr')!.minor, 120000);
      expect(parseStatementAmount('Dr 40')!.marker, 'dr');
      expect(parseStatementAmount('40 Debit')!.marker, 'dr');
      expect(parseStatementAmount('40 CREDIT')!.marker, 'cr');
    });

    test('markers and currency with no space', () {
      expect(parseStatementAmount('1,200.00Cr')!.minor, 120000);
      expect(parseStatementAmount('1,200.00Cr')!.marker, 'cr');
      expect(parseStatementAmount('500.00DR')!.marker, 'dr');
      expect(minor('Rs500'), 50000);
      expect(minor('INR500'), 50000);
    });

    test('a long reference number is not an amount', () {
      expect(parseStatementAmount('12345678901234567890123'), isNull);
      expect(parseStatementAmount('4111111111111111'), isNull);
    });

    test('not a number', () {
      expect(parseStatementAmount(''), isNull);
      expect(parseStatementAmount('abc'), isNull);
      expect(parseStatementAmount('-'), isNull);
    });
  });

  test('saves oldest first, money in before money out on the same day', () {
    ImportDraft draft(int day, {required bool out, String text = ''}) =>
        ImportDraft(
          row: ImportRow(
            lineNumber: day,
            raw: const [],
            date: DateTime(2026, 11, day),
            description: text,
            amountMinor: 100,
            moneyOut: out,
          ),
          status: DraftStatus.ready,
          include: true,
          type: out ? 'expense' : 'income',
          category: '',
          source: CategorySource.none,
        );
    final ordered = inSavingOrder([
      draft(20, out: true, text: 'newest'),
      draft(5, out: true, text: 'first spend'),
      draft(5, out: true, text: 'second spend'),
      draft(5, out: false, text: 'salary'),
    ]);
    expect([for (final d in ordered) d.row.description],
        ['salary', 'first spend', 'second spend', 'newest']);
  });

  group('dates', () {
    test('formats banks use', () {
      expect(parseStatementDate('01/12/2026'), DateTime(2026, 12, 1));
      expect(parseStatementDate('01-12-26'), DateTime(2026, 12, 1));
      expect(parseStatementDate('1 Dec 2026'), DateTime(2026, 12, 1));
      expect(parseStatementDate('01-Dec-26'), DateTime(2026, 12, 1));
      expect(parseStatementDate('01-DEC-2026'), DateTime(2026, 12, 1));
      expect(parseStatementDate('2026-12-01'), DateTime(2026, 12, 1));
      expect(parseStatementDate('Dec 1, 2026'), DateTime(2026, 12, 1));
      expect(parseStatementDate('01/12/2026 10:15:30'), DateTime(2026, 12, 1));
      expect(parseStatementDate('01/12/2026 10:15 PM'), DateTime(2026, 12, 1));
    });

    test('rejects impossible dates and text', () {
      expect(parseStatementDate('31/02/2026'), isNull);
      expect(parseStatementDate('Date'), isNull);
      expect(parseStatementDate(''), isNull);
      expect(parseStatementDate('13/13/2026'), isNull);
    });

    test('day first by default, month first when the data says so', () {
      expect(parseStatementDate('03/04/2026'), DateTime(2026, 4, 3));
      expect(parseStatementDate('03/04/2026', dayFirst: false),
          DateTime(2026, 3, 4));
      expect(guessDayFirst(['03/04/2026', '25/04/2026']), isTrue);
      expect(guessDayFirst(['03/04/2026', '04/25/2026']), isFalse);
      expect(guessDayFirst(['03/04/2026']), isTrue);
    });
  });

  group('bank layouts', () {
    test('HDFC savings with a preamble and a footer', () {
      const csv = '''
Account Name,SAMPLE CUSTOMER
Statement From,01/12/2026,To,31/12/2026
,,,
Date,Narration,Chq./Ref.No.,Value Dt,Withdrawal Amt.,Deposit Amt.,Closing Balance
01/12/26,UPI-SWIGGY-swiggy@icici-ICIC0000001-433,0000433,01/12/26,350.00,,45650.50
02/12/26,NEFT CR-ACME CORP-SALARY DEC,N433,02/12/26,,"85,000.00","1,30,650.50"
03/12/26,ATM WDL 1234,000011,03/12/26,"2,000.00",,"1,28,650.50"
,,,,,,
STATEMENT SUMMARY,,,,,,
Opening Balance,Debits,Credits,Closing Bal,,,
''';
      final rows = load(csv);
      expect(rows.length, 3);
      expect(rows[0].date, DateTime(2026, 12, 1));
      expect(rows[0].amountMinor, 35000);
      expect(rows[0].moneyOut, isTrue);
      expect(rows[0].balanceMinor, 4565050);
      expect(rows[1].moneyOut, isFalse);
      expect(rows[1].amountMinor, 8500000);
      expect(rows[2].amountMinor, 200000);
      expect(rows.every((r) => r.isValid), isTrue);
    });

    test('ICICI savings', () {
      const csv = '''
S No.,Value Date,Transaction Date,Cheque Number,Transaction Remarks,Withdrawal Amount (INR ),Deposit Amount (INR ),Balance (INR )
1,01/12/2026,01/12/2026,,UPI/412345/ZOMATO/zomato@hdfc,"1,249.00",0.00,"20,000.00"
2,02/12/2026,02/12/2026,,MMT/IMPS/987/REFUND,0.00,500.00,"20,500.00"
''';
      final rows = load(csv);
      expect(rows.length, 2);
      expect(rows[0].moneyOut, isTrue);
      expect(rows[0].amountMinor, 124900);
      expect(rows[1].moneyOut, isFalse);
      expect(rows[1].amountMinor, 50000);
    });

    test('SBI with month names', () {
      const csv = '''
Txn Date,Value Date,Description,Ref No./Cheque No.,Debit,Credit,Balance
1 Dec 2026,1 Dec 2026,BY TRANSFER-INB IMPS/P2A/123,TRANSFER,,"12,000.00","50,000.00"
5 Dec 2026,5 Dec 2026,TO TRANSFER-UPI/DR/55/RAPIDO,TRANSFER,89.00,,"49,911.00"
''';
      final rows = load(csv);
      expect(rows.map((r) => r.date), [DateTime(2026, 12, 1), DateTime(2026, 12, 5)]);
      expect(rows[0].moneyOut, isFalse);
      expect(rows[1].moneyOut, isTrue);
      expect(rows[1].amountMinor, 8900);
    });

    test('Axis with DR and CR columns', () {
      const csv = '''
SRL NO,Tran Date,CHQNO,PARTICULARS,DR,CR,BAL,SOL
1,01-12-2026,,UPI/P2M/433/BIGBASKET,"1,800.00",,"9,000.00",1234
2,03-12-2026,,NEFT-INTEREST,,45.50,"9,045.50",1234
''';
      final rows = load(csv);
      expect(rows.length, 2);
      expect(rows[0].amountMinor, 180000);
      expect(rows[0].moneyOut, isTrue);
      expect(rows[1].moneyOut, isFalse);
    });

    test('Kotak with one amount column and a Dr/Cr column', () {
      const csv = '''
Sl. No.,Transaction Date,Value Date,Description,Chq / Ref No,Debit/Credit,Balance,Dr / Cr
1,01-12-2026,01-12-2026,UPI-ZEPTO,433,"220.00","3,000.00",DR
2,02-12-2026,02-12-2026,SALARY,434,"50,000.00","53,000.00",CR
''';
      final rows = load(csv);
      expect(rows.length, 2);
      expect(rows[0].moneyOut, isTrue);
      expect(rows[0].amountMinor, 22000);
      expect(rows[1].moneyOut, isFalse);
      expect(rows[1].amountMinor, 5000000);
    });

    test('ICICI credit card with a sign column', () {
      const csv = '''
Date,Sr.No.,Transaction Details,Reward Point Header,Intl.#,Amount(in Rs),BillingAmountSign
01/12/2026,1,AMAZON PAY INDIA,0,0,"1,299.00",
05/12/2026,2,BBPS PAYMENT RECEIVED THANK YOU,0,0,"5,000.00",CR
''';
      final rows = load(csv, card: true);
      expect(rows.length, 2);
      expect(rows[0].moneyOut, isTrue);
      expect(rows[1].moneyOut, isFalse);
    });

    test('card statement with Cr suffix and no other marker', () {
      const csv = '''
Date,Transaction Description,Amount
01/12/2026 10:15:00,FLIPKART,2499.00
06/12/2026 09:00:00,PAYMENT RECEIVED,"10,000.00 Cr"
07/12/2026 12:00:00,REFUND MYNTRA,300.00 Cr
''';
      final rows = load(csv, card: true);
      expect(rows.length, 3);
      expect(rows[0].moneyOut, isTrue);
      expect(rows[1].moneyOut, isFalse);
      expect(rows[2].moneyOut, isFalse);
      expect(rows[2].amountMinor, 30000);
    });

    test('single signed amount on a bank account: minus is money out', () {
      const csv = '''
Date,Description,Amount
01/12/2026,COFFEE,-120.00
02/12/2026,REFUND,120.00
''';
      final rows = load(csv);
      expect(rows[0].moneyOut, isTrue);
      expect(rows[1].moneyOut, isFalse);
    });

    test('unreadable dates are reported, not dropped', () {
      const csv = '''
Date,Narration,Withdrawal Amt.,Deposit Amt.
01/12/2026,OK,10.00,
someday,BROKEN,5.00,
03/12/2026,NO MONEY,,
''';
      final rows = load(csv);
      expect(rows.length, 3);
      expect(rows[0].isValid, isTrue);
      expect(rows[1].error, contains('date'));
      expect(rows[2].error, isNotNull);
    });

    test('no recognisable header', () {
      expect(detectStatementHeader(parseCsv('hello,world\n1,2\n')), isNull);
    });
  });

  group('duplicates', () {
    ImportRow row(DateTime d, int amount, {bool out = true}) => ImportRow(
          lineNumber: 1,
          raw: const [],
          date: d,
          amountMinor: amount,
          moneyOut: out,
        );

    test('matches by date, amount and direction', () {
      final d = DateTime(2026, 12, 1);
      final result = findDuplicates(
        [row(d, 100), row(d, 100, out: false), row(DateTime(2026, 12, 2), 100)],
        [ExistingTransaction(date: d, amountMinor: 100, moneyOut: true)],
      );
      expect(result, [true, false, false]);
    });

    test('counts, so two identical purchases are not both swallowed', () {
      final d = DateTime(2026, 12, 1);
      final result = findDuplicates(
        [row(d, 100), row(d, 100), row(d, 100)],
        [
          ExistingTransaction(date: d, amountMinor: 100, moneyOut: true),
          ExistingTransaction(date: d, amountMinor: 100, moneyOut: true),
        ],
      );
      expect(result, [true, true, false]);
    });

    test('re-importing the same file finds everything', () {
      const csv = '''
Date,Narration,Withdrawal Amt.,Deposit Amt.
01/12/2026,A,10.00,
01/12/2026,A,10.00,
02/12/2026,B,,20.00
''';
      final rows = load(csv);
      final existing = [
        for (final r in rows)
          ExistingTransaction(
              date: r.date!, amountMinor: r.amountMinor, moneyOut: r.moneyOut)
      ];
      expect(findDuplicates(rows, existing), [true, true, true]);
    });
  });

  group('categories', () {
    const rules = [
      CategoryRule(
          id: 'r1', pattern: 'amazon', kind: 'expense', category: 'Shopping'),
      CategoryRule(
          id: 'r2',
          pattern: 'amazon pay',
          kind: 'expense',
          category: 'Bills & Utilities'),
    ];

    test('the longest matching pattern wins', () {
      final choice = chooseCategory(
          description: 'UPI-AMAZON PAY INDIA', moneyOut: true, rules: rules);
      expect(choice!.category, 'Bills & Utilities');
      expect(choice.source, CategorySource.rule);
      expect(choice.ruleId, 'r2');
    });

    test('rules respect expense vs income', () {
      expect(
        chooseCategory(description: 'AMAZON ORDER', moneyOut: false, rules: rules),
        isNull,
      );
    });

    test('built-in hints apply only when the category exists', () {
      final known = {'food delivery'};
      expect(
        chooseCategory(
                description: 'UPI SWIGGY',
                moneyOut: true,
                rules: const [],
                knownCategories: known)!
            .category,
        'Food Delivery',
      );
      expect(
        chooseCategory(
            description: 'UPI ZEPTO',
            moneyOut: true,
            rules: const [],
            knownCategories: known),
        isNull,
      );
    });

    test('short keywords match whole words only', () {
      expect(
        chooseCategory(description: 'COCA COLA', moneyOut: true, rules: const []),
        isNull,
      );
      expect(
        chooseCategory(description: 'OLA CABS', moneyOut: true, rules: const [])!
            .category,
        'Cab & Auto',
      );
    });

    test('suggested rule pattern skips payment words and bank names', () {
      expect(
          suggestRulePattern('UPI-SWIGGY-swiggy@icici-ICIC0000001-433-Payment'),
          'swiggy');
      expect(suggestRulePattern('POS 4567XXXXXX1234 AMAZON PAY INDIA'), 'amazon');
      expect(suggestRulePattern('NEFT-HDFC-123456'), isNull);
    });
  });

  group('drafts', () {
    ImportRow r(String desc, {bool out = true, int amount = 10000}) => ImportRow(
          lineNumber: 2,
          raw: const [],
          date: DateTime(2026, 12, 1),
          description: desc,
          amountMinor: amount,
          moneyOut: out,
        );

    test('duplicates and card bill payments are unticked by default', () {
      final rows = [
        r('SWIGGY'),
        r('PAYMENT RECEIVED THANK YOU', out: false, amount: 500000),
        r('FLIPKART'),
      ];
      final drafts = buildDrafts(
        rows: rows,
        existing: [
          ExistingTransaction(
              date: DateTime(2026, 12, 1), amountMinor: 10000, moneyOut: true)
        ],
        rules: const [],
        isCreditCard: true,
      );
      expect(drafts[0].status, DraftStatus.duplicate);
      expect(drafts[0].include, isFalse);
      expect(drafts[1].status, DraftStatus.cardPayment);
      expect(drafts[1].include, isFalse);
      // The existing transaction only covers one of the two identical rows.
      expect(drafts[2].status, DraftStatus.ready);
      expect(drafts[2].include, isTrue);
    });

    test('summary counts what will be imported', () {
      final drafts = buildDrafts(
        rows: [r('A', amount: 1000), r('B', out: false, amount: 5000)],
        existing: const [],
        rules: const [],
        isCreditCard: false,
      );
      final summary = summariseDrafts(drafts);
      expect(summary.count, 2);
      expect(summary.expenseMinor, 1000);
      expect(summary.incomeMinor, 5000);
      expect(summary.uncategorised, 2);
    });

    test('sweeps to and from a linked deposit are left out', () {
      final drafts = buildDrafts(
        rows: [
          r('UPI/SAMPLE STORE/store@upi/Snacks', amount: 11000),
          r('000000000123: Rev Sweep From', out: false, amount: 11000),
          r('SWEEP TO FD 0000123', amount: 500000),
        ],
        existing: const [],
        rules: const [],
        isCreditCard: false,
      );
      // The payment itself is real spending.
      expect(drafts[0].status, DraftStatus.ready);
      expect(drafts[1].status, DraftStatus.sweep);
      expect(drafts[1].include, isFalse);
      expect(drafts[2].status, DraftStatus.sweep);
      final summary = summariseDrafts(drafts);
      expect(summary.expenseMinor, 11000);
      expect(summary.incomeMinor, 0);
    });

    test('sweeps recorded as transfers are not money in or out', () {
      final drafts = buildDrafts(
        rows: [
          r('A', amount: 1000),
          r('Rev Sweep From', out: false, amount: 5000),
        ],
        existing: const [],
        rules: const [],
        isCreditCard: false,
      );
      drafts[1]
        ..include = true
        ..transferAccountId = 'fd'
        ..type = 'transfer';
      final summary = summariseDrafts(drafts);
      expect(summary.count, 2);
      expect(summary.transfers, 1);
      expect(summary.incomeMinor, 0);
      expect(summary.expenseMinor, 1000);
    });

    test('ordinary words are not sweeps', () {
      expect(looksLikeSweep('SWEETS AND SNACKS'), isFalse);
      expect(looksLikeSweep('NEFT/SWEEPER SALARY'), isFalse);
      expect(looksLikeSweep('AUTO SWEEP-IN'), isTrue);
    });

    test('errors are never included', () {
      final drafts = buildDrafts(
        rows: const [
          ImportRow(lineNumber: 3, raw: [], error: 'Could not read the date')
        ],
        existing: const [],
        rules: const [],
        isCreditCard: false,
      );
      expect(drafts.single.status, DraftStatus.error);
      expect(drafts.single.include, isFalse);
    });
  });
}
