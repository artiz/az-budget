import 'dart:convert';
import 'dart:io';

import 'package:az_budget/budget/budget_file.dart';
import 'package:az_budget/budget/budget_service.dart';
import 'package:az_budget/import/document_templates.dart';
import 'package:az_budget/import/exchange_rates.dart';
import 'package:az_budget/import/statement_import.dart';
import 'package:az_budget/ocr/ocr_types.dart';
import 'package:az_budget/storage/app_settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'budget_service_test.dart' show FakeFolder;

// Synthetic documents shaped like the real ones (names, IBANs and numbers
// made up).

/// A George "Transaktion" printout as the app's OCR text: one line per row
/// of boxes, a label and its value on the same row.
const georgeRows = '''
ERSTES SPARKASSES
Muster Fitness GmbH
Einzug fuer Muster Kids Club  -79,00 EUR
Name  Max Mustermann
IBAN  AT001234567890123456
BIC/SWIFT  GIBAATWWXXX
Partner  Muster Fitness GmbH
Sendername  Muster Fitness GmbH
IBAN  DE00123456789012345678
Buchungsinfo  Einzug fuer Muster Kids Club
/1--0067-0000087 Muster Kids 79.00 E
UR 01.12.26-31.12.26
Auftraggeberreferenz  STL001ABCDEF
Buchungsdatum  03.12.2026
Valuta (Wertstellung)  03.12.2026
Mandats ID  MLREF100000
Buchungsreferenz  201002612022AEI-24E0RL000000
Diese Transaktion wurde gebucht.  Gedruckt am: 03.12.2026
''';

/// The same kind of printout with OCR putting every label above its value.
const georgeColumns = '''
ERSTE SPARKASSE
Beispiel Verband Wien
Max Mustermann
-57,50 EUR
Partner
Beispiel Verband Wien
Zahlungsreferenz
261001000000
Buchungsdatum
30.11.2026
Valuta (Wertstellung)
30.11.2026
Diese Transaktion wurde gebucht.
Gedruckt am: 30.11.2026
''';

/// Money received: a plus sign.
const georgeIncome = '''
Beispiel Arbeitgeber GmbH
Gehalt November  +2.345,67 EUR
Partner  Beispiel Arbeitgeber GmbH
Buchungsdatum  28.11.2026
Diese Transaktion wurde gebucht.  Gedruckt am: 28.11.2026
''';

/// An ERIP payment check from the text layer ("label  value" rows).
const eripCheck = '''
Номер карт-чека  1000000000
Дата  28.11.2026 20:46:17
Карта  Дебетовая карта (**** 0000)
Плательщик  Иванов Иван Иванович
Услуга  Пополнение карточки
Лицевой счет  375290000000
Сумма  180.00 BYN
Канал  Мобильный банкинг
Детали платежа
Сумма: 180 BYN
''';

MockClient nbrb() => MockClient((req) async => http.Response(jsonEncode({'Cur_Scale': 1, 'Cur_OfficialRate': 3.2983}), 200));

void main() {
  final george = builtInTemplates.firstWhere((t) => t.id == 'erste-george-transaktion');
  final erip = builtInTemplates.firstWhere((t) => t.id == 'erip-kart-chek');

  test('George, label and value on one row: payee, signed amount, booking date, purpose', () {
    final b = george.read(georgeRows)!;
    expect(b.payee, 'Muster Fitness GmbH');
    expect((b.amount, b.currency), (-79.0, 'EUR'));
    expect(b.date, DateTime(2026, 12, 3));
    expect(b.purpose, 'Einzug fuer Muster Kids Club');
  });

  test('George, OCR with labels above values', () {
    final b = george.read(georgeColumns)!;
    expect(b.payee, 'Beispiel Verband Wien');
    expect((b.amount, b.currency), (-57.5, 'EUR'));
    expect(b.date, DateTime(2026, 11, 30));
    expect(b.purpose, '261001000000', reason: 'no Buchungsinfo: the payment reference');
  });

  test('George, money received is positive; thousands separators', () {
    final b = george.read(georgeIncome)!;
    expect((b.amount, b.currency), (2345.67, 'EUR'));
  });

  test('ERIP check: service as payee, amount always an expense, its currency', () {
    expect(george.read(eripCheck), isNull);
    final b = erip.read(eripCheck)!;
    expect(b.payee, 'Пополнение карточки');
    expect((b.amount, b.currency), (-180.0, 'BYN'));
    expect(b.date, DateTime(2026, 11, 28));
    expect(b.purpose, '375290000000');
  });

  test('George, OCR that put the value before its label (a row read right to left)', () {
    // As seen on a real printout before rows were sorted left to right.
    const reversed = '''
ERSTES SPARKASSES
Muster Fitness GmbH
-79,00 EUR  Einzug fuer Muster Kids Club
Muster Fitness GmbH  Partner
Einzug fuer Muster Kids Club  Buchungsinfo
03.12.2026  Buchungsdatum
03.12.2026  Valuta (Wertstellung)
Gedruckt am: 03.12.2026  Diese Transaktion wurde gebucht.
''';
    final b = george.read(reversed)!;
    expect((b.payee, b.amount, b.date, b.purpose), ('Muster Fitness GmbH', -79.0, DateTime(2026, 12, 3), 'Einzug fuer Muster Kids Club'));
  });

  test('a labelled amount keeps its minus; a dash after the label is a separator', () {
    const t = DocumentTemplate(id: 'x', name: 'x', match: ['Betrag'], date: TemplateField(labels: ['Datum']), amount: TemplateField(labels: ['Betrag']), payee: TemplateField(labels: ['An']));
    expect(t.read('Betrag  -850,00 EUR\nDatum - 01.12.2026\nAn - Muster GmbH')?.amount, -850.0);
    expect(t.read('Betrag: −12,50 EUR\nDatum: 01.12.2026\nAn: Muster GmbH')?.amount, -12.5);
    expect(t.read('Betrag  850,00 EUR\nDatum  01.12.2026\nAn  Muster GmbH')?.payee, 'Muster GmbH');
  });

  test('a label is a whole word: Geschäftspartner and Partnername are not Partner', () {
    final b = george.read('''
Geschäftspartner Adresse  Musterstraße 1, Wien
Partnername  Falsch GmbH
Muster GmbH  Partner
-10,00 EUR
Buchungsdatum  01.12.2026
Diese Transaktion wurde gebucht.
''')!;
    expect(b.payee, 'Muster GmbH');
  });

  test('OCR reading text: rows left to right even when a value box sits a pixel higher', () {
    OcrLine box(String t, double x0, double y0) => OcrLine(text: t, confidence: 1, detScore: 1, x0: x0, y0: y0, x1: x0 + 200, y1: y0 + 20);
    final r = OcrResult(width: 1000, height: 400, qrCodes: const [], lines: [
      box('03.12.2026', 500, 99), // value, 1 px higher than its label
      box('Buchungsdatum', 40, 100),
      box('Muster GmbH', 500, 60),
      box('Partner', 40, 61),
      box('Diese Transaktion wurde gebucht.', 40, 140),
    ]);
    expect(r.readingText(), 'Partner  Muster GmbH  \nBuchungsdatum  03.12.2026  \nDiese Transaktion wurde gebucht.  ');
  });

  test('other documents are not taken: a statement, a receipt, a printout without a date', () {
    expect(DocumentTemplate.readAny(builtInTemplates, 'SPAR  12.11.2026  23,50\nBILLA  13.11.2026  10,00'), isNull);
    expect(DocumentTemplate.readAny(builtInTemplates, 'SUMME EUR 12,30\nBAR 20,00\nRückgeld 7,70'), isNull);
    expect(george.read(georgeRows.replaceAll(RegExp(r'Buchungsdatum.*\n|Valuta.*\n'), 'Buchungsdatum\n')), isNull, reason: 'a lost field: no booking');
  });

  test('templates round-trip through JSON; a folder copy overrides by version', () {
    for (final t in builtInTemplates) {
      final back = DocumentTemplate.fromJson(jsonDecode(t.toPrettyJson()) as Map<String, Object?>);
      expect(back.read(t.id == george.id ? georgeRows : eripCheck)?.amount, t.read(t.id == george.id ? georgeRows : eripCheck)?.amount);
    }
    expect(() => DocumentTemplate.fromJson({'id': 'x'}), throwsFormatException);
    final edited = DocumentTemplate.fromJson({...george.toJson(), 'version': george.version, 'payee': {'labels': ['Sendername']}});
    final older = DocumentTemplate.fromJson({...george.toJson(), 'version': 0, 'payee': {'labels': ['Name']}});
    final mine = DocumentTemplate.fromJson({'id': 'my-bank', 'match': ['Meine Bank'], 'date': {'labels': ['Datum']}, 'payee': {'labels': ['An']}});
    final merged = DocumentTemplate.merge(builtInTemplates, [edited, mine]);
    expect(merged.first.id, 'my-bank', reason: 'added templates first');
    expect(merged.firstWhere((t) => t.id == george.id).payee.labels, ['Sendername'], reason: 'same version: the folder copy');
    expect(DocumentTemplate.merge(builtInTemplates, [older]).firstWhere((t) => t.id == george.id).payee.labels, ['Partner', 'Sendername'], reason: 'older: the built-in one');
  });

  group('import without the model', () {
    const categories = [
      BudgetCategory(name: 'Kinder', type: CategoryType.expense),
      BudgetCategory(name: 'Schulung', type: CategoryType.expense),
      BudgetCategory(name: 'Business', type: CategoryType.expense),
      BudgetCategory(name: 'Einnahmen', type: CategoryType.income),
    ];

    test('a George printout: category from history, no client needed', () async {
      final importer = StatementImporter(
        client: null,
        categories: categories,
        existing: [BudgetEntry(date: DateTime(2026, 11, 3), category: 'Kinder', description: 'Muster Fitness GmbH', amount: 79)],
        now: DateTime(2026, 12, 3),
      );
      expect(importer.readsWithoutModel(georgeRows), isTrue);
      final r = await importer.import(georgeRows, sourceDescription: 'Transaktion.pdf');
      final p = r.proposals.single;
      expect((p.entry.date, p.entry.category, p.entry.description, p.entry.amount), (DateTime(2026, 12, 3), 'Kinder', 'Muster Fitness GmbH', 79.0));
      expect(p.entry.note, 'Einzug fuer Muster Kids Club');
      expect(p.needsReview, isFalse);
      expect(p.defaultSelected, isTrue);
      expect(r.notes, contains('erste-george-transaktion'));
    });

    test('a rule names category and description; money received goes to income', () async {
      final importer = StatementImporter(
        client: null,
        categories: categories,
        existing: const [],
        now: DateTime(2026, 12, 3),
        rules: [BudgetRule(pattern: '375290000000', category: 'Schulung', description: 'Deutsch Marina')],
        rates: ExchangeRates(client: nbrb()),
      );
      final r = await importer.import(eripCheck, sourceDescription: 'paymentCheck.pdf');
      final p = r.proposals.single;
      expect((p.entry.category, p.entry.description), ('Schulung', 'Deutsch Marina'));
      expect(p.entry.amount, 54.57, reason: '180 BYN at the NBRB rate');
      expect(p.entry.note, contains('180 BYN'));
      final inc = (await importer.import(georgeIncome, sourceDescription: 's')).proposals.single;
      expect((inc.entry.category, inc.entry.amount), ('Einnahmen', -2345.67));
    });

    test('unknown payee without a key: the review asks for the category; a duplicate is found', () async {
      final booked = BudgetEntry(date: DateTime(2026, 11, 30), category: 'Business', description: 'WKO Beitrag', amount: 57.5);
      final importer = StatementImporter(client: null, categories: categories, existing: [booked], now: DateTime(2026, 12, 3));
      final p = (await importer.import(georgeColumns, sourceDescription: 's')).proposals.single;
      expect(p.question, 'Kategorie?');
      expect(p.duplicateOf, same(booked));
    });
  });

  group('templates folder', () {
    test('built-in templates are put there, folder templates are read, broken files skipped', () async {
      SharedPreferences.setMockInitialValues({});
      final settings = await AppSettings.load();
      await settings.setFolder('tree', 'Budget');
      final tmp = await Directory.systemTemp.createTemp('aztpl');
      final folder = FakeFolder(File('test/fixtures/budget_small.xlsx').readAsBytesSync());
      final budget = BudgetService(folder: folder, settings: settings, queueDir: tmp, clock: () => DateTime(2026, 12, 3));

      var templates = await budget.loadTemplates();
      expect(templates.map((t) => t.id), containsAll(builtInTemplates.map((t) => t.id)));
      final dir = await folder.ensureFolder('tree', [budget.templatesFolder]);
      final names = (await folder.listFiles(dir)).map((f) => f.name).toSet();
      expect(names, {for (final t in builtInTemplates) '${t.id}.json'}, reason: 'editable copies in the folder');

      // The owner adds a template for another bank and a broken file.
      final mine = {'id': 'meine-bank', 'name': 'Meine Bank', 'match': ['Meine Bank Beleg'], 'date': {'labels': ['Datum']}, 'payee': {'labels': ['Empfänger']}, 'amount': {'labels': ['Betrag']}};
      await folder.createFile(dir, 'meine-bank.json', 'application/json', utf8.encode(jsonEncode(mine)));
      await folder.createFile(dir, 'kaputt.json', 'application/json', utf8.encode('{"id": '));
      templates = await budget.loadTemplates();
      expect(templates.first.id, 'meine-bank');
      expect(budget.templateErrors.single, startsWith('kaputt.json'));
      final b = DocumentTemplate.readAny(templates, 'Meine Bank Beleg\nDatum: 02.12.2026\nEmpfänger: Bäckerei Muster\nBetrag: 4,20 EUR')!;
      expect((b.payee, b.amount, b.date), ('Bäckerei Muster', 4.2, DateTime(2026, 12, 2)));
      expect(DocumentTemplate.readAny(templates, georgeRows)?.templateId, 'erste-george-transaktion');
      expect((await folder.listFiles(dir)).length, 4, reason: 'nothing written twice');
      await tmp.delete(recursive: true);
    });
  });
}
