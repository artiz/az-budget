import 'dart:convert';

import 'package:az_budget/budget/budget_file.dart';
import 'package:az_budget/import/openai_client.dart';
import 'package:az_budget/import/statement_import.dart';
import 'package:az_budget/import/statement_rows.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

void main() {
  final categories = [
    const BudgetCategory(name: 'Lebensmittel', type: CategoryType.expense, hint: 'Supermarkt'),
    const BudgetCategory(name: 'Kinder', type: CategoryType.expense),
    const BudgetCategory(name: 'Bank & Gebühren', type: CategoryType.expense),
    const BudgetCategory(name: 'Kreditkarte', type: CategoryType.transfer),
    const BudgetCategory(name: 'Einnahmen', type: CategoryType.income),
  ];
  final existing = [
    BudgetEntry(date: DateTime(2026, 2, 3), category: 'Lebensmittel', description: 'Spar', amount: 45.68),
    BudgetEntry(date: DateTime(2026, 2, 5), category: 'Lebensmittel', description: 'Spar', amount: 12.3),
    BudgetEntry(date: DateTime(2026, 2, 6), category: 'Kinder', description: 'Marina', amount: 10),
  ];
  final importer = StatementImporter(
    client: OpenAiClient(apiKey: 'x', model: 'gpt-4.1-mini'),
    categories: categories,
    existing: existing,
    now: DateTime(2026, 3, 1),
  );

  test('system prompt lists the file categories with examples', () {
    final p = importer.systemPrompt();
    expect(p, contains('- Lebensmittel — expense — Supermarkt — e.g. Spar'));
    expect(p, contains('- Kreditkarte — transfer (not an expense)'));
    expect(p, contains('- Einnahmen — income'));
    expect(p, contains('NEGATIVE'));
  });

  test('schema is strict and complete', () {
    final s = StatementImporter.schema();
    expect(s['required'], ['rows', 'notes']);
    final item = (s['properties'] as Map)['rows']['items'] as Map;
    expect(item['additionalProperties'], false);
    expect((item['required'] as List).length, (item['properties'] as Map).length);
  });

  test('parses rows, enforces signs, validates categories, marks duplicates', () {
    final json = {
      'notes': '',
      'rows': [
        {'date': '2026-02-04', 'category': 'Lebensmittel', 'description': 'INTERSPAR', 'amount': 45.68, 'note': '', 'confidence': 0.9, 'alternatives': [], 'question': '', 'skip_reason': '', 'source': ''},
        {'date': '2026-02-10', 'category': 'Einnahmen', 'description': 'Kindergeld', 'amount': 502.6, 'note': '', 'confidence': 0.95, 'alternatives': [], 'question': '', 'skip_reason': '', 'source': ''},
        {'date': '2026-02-11', 'category': 'Geschenke', 'description': 'Marina', 'amount': -20, 'note': '', 'confidence': 0.4, 'alternatives': ['Kinder'], 'question': 'Taschengeld oder Geschenk?', 'skip_reason': '', 'source': ''},
        {'date': '2026-02-12', 'category': 'Bank & Gebühren', 'description': 'ATM', 'amount': 100, 'note': '', 'confidence': 0.9, 'alternatives': [], 'question': '', 'skip_reason': 'cash withdrawal', 'source': ''},
        {'date': '2026-02-20', 'category': 'Kreditkarte', 'description': 'Kreditkartenrechnung Jan. 2026', 'amount': 1825.52, 'note': '', 'confidence': 0.99, 'alternatives': [], 'question': '', 'skip_reason': '', 'source': ''},
      ],
    };
    final r = importer.parseResponse(json, sourceDescription: 'test');
    expect(r.proposals.length, 5);
    final spar = r.proposals[0];
    expect(spar.isDuplicate, isTrue);
    expect(spar.duplicateOf!.row, isNull);
    expect(spar.duplicateOf!.description, 'Spar');
    expect(spar.defaultSelected, isFalse);
    final kg = r.proposals[1];
    expect(kg.entry.amount, -502.6);
    expect(kg.defaultSelected, isTrue);
    final marina = r.proposals[2];
    // Unknown category: learned from the file ("Marina" → Kinder), flagged.
    expect(marina.entry.category, 'Kinder');
    expect(marina.entry.amount, 20);
    expect(marina.needsReview, isTrue);
    expect(marina.question, isNotNull);
    final atm = r.proposals[3];
    expect(atm.skipReason, 'cash withdrawal');
    expect(atm.defaultSelected, isFalse);
    final card = r.proposals[4];
    expect(card.entry.category, 'Kreditkarte');
    expect(card.entry.amount, 1825.52);
    expect(card.needsReview, isFalse);
  });

  test('long texts are split at line ends', () {
    final text = List.generate(300, (i) => 'line $i with some statement text 12,34-').join('\n');
    final chunks = StatementImporter.splitChunks(text, 2000);
    expect(chunks.length, greaterThan(3));
    expect(chunks.every((c) => c.length <= 2000), isTrue);
    expect(chunks.join(''), '$text\n');
    expect(StatementImporter.splitChunks('short', 2000), ['short']);
  });

  test('duplicate matching uses each existing entry once', () {
    final p = [
      ProposedEntry(entry: BudgetEntry(date: DateTime(2026, 2, 4), category: 'Kinder', description: 'a', amount: 10), confidence: 1),
      ProposedEntry(entry: BudgetEntry(date: DateTime(2026, 2, 7), category: 'Kinder', description: 'b', amount: 10), confidence: 1),
      ProposedEntry(entry: BudgetEntry(date: DateTime(2026, 2, 20), category: 'Kinder', description: 'c', amount: 10), confidence: 1),
    ];
    StatementImporter.markDuplicates(p, existing);
    expect(p[0].isDuplicate, isTrue);
    expect(p[1].isDuplicate, isFalse);
    expect(p[2].isDuplicate, isFalse);
  });

  group('the model fails while naming categories of statement rows', () {
    const statement = '''
Statement
Description  Date  Amount
POS SPAR WIEN  31/08/2026  -1,234.56
Salary ACME Ltd  01/09/2026  +3,200.00
Card payment TESCO  2026-09-02  EUR 12.30-
Refund  03/09/2026  5,00
''';

    // Both tests are about the rows path, where errors used to be swallowed.
    setUp(() => expect(StatementRows.looksLikeStatement(statement), isTrue));
    StatementImporter withResponse(http.Response res) => StatementImporter(
          client: OpenAiClient(apiKey: 'x', model: 'gpt-5-mini', http_: MockClient((_) async => res), attempts: 1),
          categories: categories,
          existing: const [],
          now: DateTime(2026, 9, 10),
        );

    test('an unavailable model stops the import so another can be chosen', () async {
      final importer = withResponse(http.Response(jsonEncode({'error': {'message': 'The model `gpt-5-mini` does not exist or you do not have access to it.', 'code': 'model_not_found'}}), 404));
      await expectLater(importer.import(statement, sourceDescription: 'test'), throwsA(isA<OpenAiModelUnavailableException>()));
    });

    test('any other error still imports the rows, without categories', () async {
      final importer = withResponse(http.Response(jsonEncode({'error': {'message': 'The server had an error.'}}), 500));
      final r = await importer.import(statement, sourceDescription: 'test');
      expect(r.proposals, hasLength(4));
      expect(r.notes, contains('model unavailable'));
    });
  });

  group('a statement across the year end', () {
    // Erste layout, names and amounts invented: December 2026 and a value
    // date in January 2027, as on a statement downloaded on New Year's Day.
    const statement = '''
Kontoauszug  Nr. 001/2027
Buchungstext/Booking Text  Valuta/Value  Beträge/Amounts in EUR
SPAR  2362 K1 23.12. 19:03  23.12.2026  87,23-
E-COMM  12,90 AT K1 05.12. 18:19  06.12.2026  12,90-
POS  41,90 AT K1 29.12. 19:56  31.12.2026  41,90-
E-COMM  15,99 NL K1 31.12. 00:00  01.01.2027  15,99-
NETFLIX.COM LOS GATOS
''';
    final booked = [
      BudgetEntry(date: DateTime(2026, 12, 23), category: 'Lebensmittel', description: 'Spar', amount: 87.23),
      BudgetEntry(date: DateTime(2026, 12, 30), category: 'Lebensmittel', description: 'Restaurant', amount: 41.90),
      BudgetEntry(date: DateTime(2026, 12, 31), category: 'Kinder', description: 'Netflix', amount: 15.99),
    ];

    test('the years to compare with come from the dates and the loaded year', () {
      expect(StatementImporter.yearsToMatch(statement, loadedYear: 2027), {2026, 2027});
      expect(StatementImporter.yearsToMatch(statement), {2026, 2027});
      expect(StatementImporter.yearsToMatch('free text without dates', loadedYear: 2027), {2027, 2026});
    });

    test('bookings in last year\'s file are duplicates, also across the year end', () async {
      final importer = StatementImporter(client: null, categories: categories, existing: booked, now: DateTime(2027, 1, 1));
      final r = await importer.import(statement, sourceDescription: 'test');
      final byAmount = {for (final p in r.proposals) p.entry.amount: p};
      expect(byAmount[87.23]!.duplicateOf, same(booked[0]));
      expect(byAmount[41.90]!.duplicateOf, same(booked[1]), reason: 'value date 31.12., booked on 30.12.');
      expect(byAmount[15.99]!.duplicateOf, same(booked[2]), reason: 'value date 01.01.2027, booked on 31.12.2026');
      expect(byAmount[15.99]!.entry.date, DateTime(2027, 1, 1));
      expect(byAmount[12.90]!.duplicateOf, isNull);
    });

    test('compared with the new year only (the bug), nothing is found', () async {
      final importer = StatementImporter(client: null, categories: categories, existing: const [], now: DateTime(2027, 1, 1));
      final r = await importer.import(statement, sourceDescription: 'test');
      expect(r.proposals.where((p) => p.duplicateOf != null), isEmpty);
    });
  });
}
