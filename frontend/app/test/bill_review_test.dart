import 'package:family_finance/models/bill_review.dart';
import 'package:flutter_test/flutter_test.dart';

ReviewLine line(String d, int a, [String c = '']) => ReviewLine(
    description: d,
    amountMinor: a,
    category: c,
    source: LineCategorySource.none);

void main() {
  test('item keys ignore sizes, units and counts', () {
    expect(billItemKey('AMUL TAAZA MILK 500ML x4'), 'amul taaza milk');
    expect(billItemKey('Amul Taaza Milk 1 L'), 'amul taaza milk');
    expect(billItemKey('SURF EXCEL MATIC 2KG'), 'surf excel matic');
    expect(billItemKey('123 456'), '');
  });

  test('earlier choices are remembered, newest first', () {
    final memory = buildItemMemory([
      {'description': 'AMUL TAAZA MILK 500ML', 'category_name': 'Dairy'},
      {'description': 'Amul Taaza Milk 1L', 'category_name': 'Groceries'},
    ]);
    expect(memory['amul taaza milk'], 'Dairy');
    final (category, source) = suggestLineCategory(
      description: 'AMUL TAAZA MILK 1L',
      memory: memory,
      rules: const [],
      knownCategories: null,
    );
    expect(category, 'Dairy');
    expect(source, LineCategorySource.remembered);
  });

  test('a differently printed name of the same item is remembered too', () {
    final memory = buildItemMemory([
      {'description': 'AMUL TAAZA TONED MILK', 'category_name': 'Dairy'},
    ]);
    final (category, _) = suggestLineCategory(
      description: 'Amul Taaza Homogenised',
      memory: memory,
      rules: const [],
      knownCategories: null,
    );
    expect(category, 'Dairy');
  });

  test('then the bill reader, then the bill, then nothing', () {
    final (c1, s1) = suggestLineCategory(
      description: 'XYZ thing',
      memory: const {},
      rules: const [],
      knownCategories: {'household'},
      billReaderGuess: 'Household',
      billCategory: 'Groceries',
    );
    expect((c1, s1), ('Household', LineCategorySource.billReader));
    final (c2, s2) = suggestLineCategory(
      description: 'XYZ thing',
      memory: const {},
      rules: const [],
      knownCategories: {'groceries'},
      billCategory: 'Groceries',
    );
    expect((c2, s2), ('Groceries', LineCategorySource.bill));
    final (c3, s3) = suggestLineCategory(
      description: 'XYZ thing',
      memory: const {},
      rules: const [],
      knownCategories: const {},
    );
    expect((c3, s3), ('', LineCategorySource.none));
  });

  test('sharing adds up exactly', () {
    expect(shareAcross([300, 100], 4), [303, 101]);
    expect(shareAcross([100, 100, 100], 100).fold<int>(0, (s, a) => s + a), 400);
    expect(shareAcross([500, 250], -75), [450, 225]);
    expect(shareAcross([100], 0), [100]);
  });

  group('splitAmounts', () {
    test('delivery goes to the entry\'s own category', () {
      expect(
        splitAmounts([('Clothing', 40000), ('Toys', 10000)],
            totalMinor: 54000, fallback: 'Shopping'),
        {'Clothing': 40000, 'Toys': 10000, 'Shopping': 4000},
      );
    });

    test('a discount is shared and never makes an amount negative', () {
      final split = splitAmounts([('Clothing', 70000), ('Toys', 10000)],
          totalMinor: 60000, fallback: 'Groceries');
      expect(split, {'Clothing': 52500, 'Toys': 7500});
    });

    test('odd amounts still add up exactly', () {
      final split = splitAmounts([('A', 333), ('B', 333), ('C', 335)],
          totalMinor: 1000, fallback: 'A');
      expect(split.values.fold<int>(0, (s, v) => s + v), 1000);
      expect(split.values.every((v) => v > 0), isTrue);
    });

    test('nothing to split without lines, or with one category', () {
      expect(splitAmounts([], totalMinor: 100, fallback: 'A'), isEmpty);
      expect(splitAmounts([('B', 60), ('B', 30)], totalMinor: 100, fallback: 'A'),
          isEmpty);
    });
  });

  group('planBillEntries', () {
    List<ReviewLine> bill() => [
          line('Milk', 27200, 'Milk & Vegetables'),
          line('Rice', 64900, 'Groceries'),
          line('Dal', 21000, 'Groceries'),
          line('T-shirt', 29900, 'Shopping'),
        ];

    test('by category, everything kept, matches the bill total', () {
      final entries = planBillEntries(
        lines: bill(),
        billTotalMinor: 143000,
        mode: BillSaveMode.byCategory,
        shopName: 'D-Mart',
      );
      expect(entries.map((e) => e.category),
          ['Groceries', 'Shopping', 'Milk & Vegetables']);
      expect(entries.fold<int>(0, (s, e) => s + e.amountMinor), 143000);
      expect(entries.first.lines, [1, 2]);
      expect(entries.first.description, 'D-Mart · Groceries');
    });

    test('an unticked line is left out, with its share of charges', () {
      final lines = bill()..[3].selected = false;
      final entries = planBillEntries(
        lines: lines,
        billTotalMinor: 143000,
        mode: BillSaveMode.byCategory,
        shopName: 'D-Mart',
      );
      final total = entries.fold<int>(0, (s, e) => s + e.amountMinor);
      // Lines 113,100 of 143,000; the 0 charge difference is shared.
      expect(total, 113100);
      expect(entries.any((e) => e.category == 'Shopping'), isFalse);
    });

    test('one entry goes under the biggest category', () {
      final entries = planBillEntries(
        lines: bill(),
        billTotalMinor: null,
        mode: BillSaveMode.one,
        shopName: 'D-Mart',
      );
      expect(entries.single.category, 'Groceries');
      expect(entries.single.amountMinor, 143000);
      expect(entries.single.lines, [0, 1, 2, 3]);
    });

    test('each line, and a blank category goes to the fallback', () {
      final lines = bill()..[0].category = '';
      final entries = planBillEntries(
        lines: lines,
        billTotalMinor: 142000, // a ₹10 discount
        mode: BillSaveMode.eachLine,
        shopName: 'D-Mart',
      );
      expect(entries, hasLength(4));
      expect(entries.first.category, 'Uncategorised');
      expect(entries.fold<int>(0, (s, e) => s + e.amountMinor), 142000);
    });

    test('nothing ticked, nothing to save', () {
      final lines = bill();
      for (final l in lines) {
        l.selected = false;
      }
      expect(
          planBillEntries(
              lines: lines,
              billTotalMinor: 143000,
              mode: BillSaveMode.one,
              shopName: ''),
          isEmpty);
    });
  });

  group('on-device AI', () {
    final cats = ['Groceries', 'Household', 'Personal Care'];

    test('asks only about lines without a good category', () {
      final lines = [
        ReviewLine(
            description: 'Milk',
            amountMinor: 1,
            category: 'Dairy',
            source: LineCategorySource.remembered),
        line('Harpic 500ml', 1),
        ReviewLine(
            description: 'Soap',
            amountMinor: 1,
            category: 'Groceries',
            source: LineCategorySource.bill),
      ];
      final ask = linesForAi(lines);
      expect(ask, [1, 2]);
      final prompt = billCategoryPrompt(
          lines: lines, ask: ask, categories: cats, shop: 'D-Mart');
      expect(prompt, contains('2: Harpic 500ml'));
      expect(prompt, contains('3: Soap'));
      expect(prompt, isNot(contains('1: Milk')));
      expect(prompt, contains('Groceries, Household, Personal Care'));
    });

    test('reads the answer, ignoring unknown names and lines not asked', () {
      const answer = """Sure!
2: household
3. Personal Care
1: Groceries
4: Electronics
- 3: Groceries""";
      expect(
          parseBillCategoryAnswer(answer, asked: [1, 2, 3], categories: cats),
          {1: 'Household', 2: 'Personal Care'});
    });
  });
}
