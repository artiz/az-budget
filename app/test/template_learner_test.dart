import 'dart:convert';
import 'dart:io';

import 'package:az_budget/app.dart';
import 'package:az_budget/budget/budget_file.dart';
import 'package:az_budget/budget/budget_service.dart';
import 'package:az_budget/import/document_templates.dart';
import 'package:az_budget/import/openai_client.dart';
import 'package:az_budget/import/statement_import.dart';
import 'package:az_budget/import/template_learner.dart';
import 'package:az_budget/l10n/app_localizations.dart';
import 'package:az_budget/ocr/engine_controller.dart';
import 'package:az_budget/storage/app_settings.dart';
import 'package:az_budget/ui/import_review_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'budget_service_test.dart' show FakeFolder;
import 'document_templates_test.dart' show georgeRows, eripCheck;
import 'statement_rows_test.dart' show statement;

// Synthetic documents of formats the app does not know (banks, names and
// numbers made up).

/// A transfer confirmation of a banking app: "label  value" rows, a
/// printed-on date that is the booking day too.
String transfer({String payee = 'Hausverwaltung Muster GmbH', String amount = '-850,00', String date = '01.12.2026', String purpose = 'Miete Dezember'}) =>
    '''
Beispielbank
Überweisungsdetails
Empfänger  $payee
Betrag  $amount EUR
Ausführungsdatum  $date
Verwendungszweck  $purpose
Erstellt am  $date
Auftrag erfolgreich ausgeführt
''';

/// A payment receipt read by OCR in a column: every label above its value,
/// the amount without a sign.
String receiptColumn({String payee = 'Мобильный оператор', String amount = '25,50', String date = '15.11.2026'}) =>
    '''
Квитанция об оплате
Дата операции
$date
Получатель
$payee
Сумма
$amount BYN
Операция выполнена успешно
''';

const receipt = '''
BILLA AG
Brot  2,49
Milch  1,29
SUMME EUR  3,78
Datum  02.12.2026
Danke für Ihren Einkauf
''';

ConfirmedBooking confirmed({DateTime? date, double amount = 850, String currency = 'EUR', String payee = 'Hausverwaltung Muster GmbH', bool expense = true}) =>
    ConfirmedBooking(date: date ?? DateTime(2026, 12, 1), amount: amount, currency: currency, payee: payee, expense: expense);

/// The model's answer: one row.
MockClient model(Map<String, Object?> row) => MockClient(
  (req) async => http.Response(
    jsonEncode({
      'choices': [
        {
          'message': {
            'content': jsonEncode({
              'notes': '',
              'rows': [
                {'note': '', 'confidence': 0.9, 'alternatives': [], 'question': '', 'skip_reason': '', 'source': '', 'currency': 'EUR', ...row},
              ],
            }),
          },
        },
      ],
    }),
    200,
    headers: {'content-type': 'application/json; charset=utf-8'},
  ),
);

void main() {
  test('a transfer confirmation: fields by their labels, a fixed sentence to know it by', () {
    final t = TemplateLearner.learn(transfer(), confirmed())!;
    expect(TemplateLearner.isLearned(t), isTrue);
    expect(t.date.labels, ['Ausführungsdatum'], reason: 'not "Erstellt am", though it shows the same day');
    expect(t.amount.labels, ['Betrag']);
    expect(t.payee.labels, ['Empfänger']);
    expect(t.purpose.labels, ['Verwendungszweck']);
    expect(t.match, containsAll(['Auftrag erfolgreich ausgeführt', 'Ausführungsdatum', 'Empfänger']));
    expect(t.match.any((m) => m.contains('Hausverwaltung') || m.contains('Miete')), isFalse, reason: 'nothing of this one payment');
    expect(t.alwaysExpense, isFalse, reason: 'the amount has its sign');

    // The next document of the kind is read without the model.
    final b = t.read(transfer(payee: 'Stadtwerke Muster', amount: '-61,20', date: '05.12.2026', purpose: 'Strom'))!;
    expect((b.payee, b.amount, b.currency, b.date, b.purpose), ('Stadtwerke Muster', -61.2, 'EUR', DateTime(2026, 12, 5), 'Strom'));
    // Learned from another document of the kind: the same template, not a second one.
    final again = TemplateLearner.learn(transfer(payee: 'Stadtwerke Muster', amount: '-61,20', date: '05.12.2026'), confirmed(payee: 'Stadtwerke Muster', amount: 61.2, date: DateTime(2026, 12, 5)))!;
    expect(again.id, t.id);
  });

  test('a column layout without a sign: labels above values, always an expense', () {
    final t = TemplateLearner.learn(receiptColumn(), confirmed(date: DateTime(2026, 11, 15), amount: 25.5, currency: 'BYN', payee: 'Мобильный оператор'))!;
    expect(t.payee.labels, ['Получатель']);
    expect(t.alwaysExpense, isTrue);
    final b = t.read(receiptColumn(payee: 'Интернет-провайдер', amount: '40,00', date: '20.11.2026'))!;
    expect((b.payee, b.amount, b.currency, b.date), ('Интернет-провайдер', -40.0, 'BYN', DateTime(2026, 11, 20)));
    // Money received with a bare amount: the next one could be a payment.
    expect(TemplateLearner.learn(receiptColumn(), confirmed(date: DateTime(2026, 11, 15), amount: 25.5, currency: 'BYN', payee: 'Мобильный оператор', expense: false)), isNull);
  });

  test('nothing is learned when the document does not show what was booked', () {
    expect(TemplateLearner.learn(transfer(), confirmed(payee: 'Miete Wohnung')), isNull, reason: 'the description is not printed');
    expect(TemplateLearner.learn(transfer(), confirmed(amount: 851)), isNull, reason: 'the amount was corrected');
    expect(TemplateLearner.learn(transfer(), confirmed(date: DateTime(2026, 12, 2))), isNull, reason: 'another day');
    expect(TemplateLearner.learn(transfer(), confirmed(currency: 'USD')), isNull, reason: 'another currency');
    expect(TemplateLearner.learn(transfer(), confirmed(expense: false)), isNull, reason: 'the document says it was paid');
    expect(TemplateLearner.learn(transfer() * 30, confirmed()), isNull, reason: 'too long for one payment');
  });

  test('a learned template reads no other document', () {
    final t = TemplateLearner.learn(transfer(), confirmed())!;
    for (final other in [receipt, statement, georgeRows, eripCheck, receiptColumn()]) {
      expect(t.read(other), isNull, reason: other.split('\n').first);
    }
  });

  group('import', () {
    const categories = [BudgetCategory(name: 'Wohnen', type: CategoryType.expense), BudgetCategory(name: 'Einnahmen', type: CategoryType.income)];
    StatementImporter importer({MockClient? client, List<DocumentTemplate> templates = builtInTemplates}) => StatementImporter(
      client: client == null ? null : OpenAiClient(apiKey: 'k', model: 'gpt-5-mini', http_: client),
      categories: categories,
      existing: const [],
      now: DateTime(2026, 12, 3),
      templates: templates,
    );
    final row = {'date': '2026-12-01', 'category': 'Wohnen', 'description': 'Hausverwaltung Muster GmbH', 'amount': 850};

    test('one payment the model read is offered for learning; statements and known formats are not', () async {
      final r = await importer(client: model(row)).import(transfer(), sourceDescription: 's');
      expect(r.learnFrom, transfer().trim());
      expect(r.templateId, isNull);
      // George with its booking date lost by OCR: the format is known.
      final broken = georgeRows.replaceAll(RegExp(r'Buchungsdatum.*\n|Valuta.*\n'), 'Buchungsdatum\n');
      expect(builtInTemplates.first.read(broken), isNull);
      expect((await importer(client: model(row)).import(broken, sourceDescription: 's')).learnFrom, isNull);
      // A template's read names the template.
      expect((await importer().import(georgeRows, sourceDescription: 's')).templateId, 'erste-george-transaktion');
    });

    test('the learned template reads the next document; a statement is never taken for one payment', () async {
      final t = TemplateLearner.learn(transfer(), confirmed())!;
      final imp = importer(templates: [t, ...builtInTemplates]);
      final r = await imp.import(
        transfer(payee: 'Stadtwerke Muster', amount: '-61,20', date: '05.12.2026'),
        sourceDescription: 's',
      );
      expect((r.proposals.single.entry.description, r.proposals.single.entry.amount, r.templateId), ('Stadtwerke Muster', 61.2, t.id));
      expect(r.learnFrom, isNull);

      // A learned template that would also match a statement.
      const greedy = DocumentTemplate(
        id: '${TemplateLearner.idPrefix}greedy',
        name: 'greedy',
        match: ['Kontoauszug', 'SPAR'],
        date: TemplateField(labels: ['SPAR']),
        amount: TemplateField(),
        payee: TemplateField(labels: ['POS']),
      );
      expect(greedy.read(statement), isNotNull);
      final rows = await importer(templates: [greedy]).import(statement, sourceDescription: 'Kontoauszug.pdf');
      expect(rows.proposals.length, greaterThan(3), reason: 'read row by row');
    });
  });

  group('templates folder and review', () {
    late Directory tmp;
    late FakeFolder folder;
    late AppSettings settings;
    late BudgetService budget;

    Future<void> setUpBudget() async {
      SharedPreferences.setMockInitialValues({});
      settings = await AppSettings.load();
      await settings.setFolder('tree', 'Budget');
      tmp = Directory.systemTemp.createTempSync('azlearn');
      folder = FakeFolder(File('test/fixtures/budget_small.xlsx').readAsBytesSync());
      budget = BudgetService(folder: folder, settings: settings, queueDir: tmp, clock: () => DateTime(2026, 12, 3));
    }

    Future<Set<String>> templateFiles() async => (await folder.listFiles(await folder.ensureFolder('tree', [budget.templatesFolder]))).map((f) => f.name).toSet();

    test('saved as a file, used first, read back, deleted', () async {
      await setUpBudget();
      await budget.loadTemplates();
      final t = TemplateLearner.learn(transfer(), confirmed())!;
      await budget.saveTemplate(t);
      expect(await templateFiles(), contains('${t.id}.json'));
      expect(budget.templates.first.id, t.id);
      await budget.saveTemplate(t);
      expect((await templateFiles()).where((n) => n.startsWith('learned-')), hasLength(1), reason: 'saved again: the same file');
      final loaded = await budget.loadTemplates();
      expect(loaded.first.id, t.id);
      expect(DocumentTemplate.readAny(loaded, transfer(payee: 'Stadtwerke Muster'))?.payee, 'Stadtwerke Muster');
      await budget.deleteTemplate(t.id);
      expect(await templateFiles(), isNot(contains('${t.id}.json')));
      expect(budget.templates.map((x) => x.id), isNot(contains(t.id)));
      tmp.deleteSync(recursive: true);
    });

    test('the folder is named in the file\'s language; another language\'s folder is still read', () async {
      await setUpBudget();
      await settings.setLocaleCode('ru');
      expect(budget.templatesFolder, 'Шаблоны', reason: 'no file yet: the app language');
      await budget.sync();
      expect(budget.file!.language, 'de');
      expect(budget.templatesFolder, 'Vorlagen', reason: 'a German file: Vorlagen/, whatever the app language');

      // A template learned while the year's file was English.
      final t = TemplateLearner.learn(transfer(), confirmed())!;
      final english = await folder.ensureFolder('tree', const ['Templates']);
      await folder.createFile(english, '${t.id}.json', 'application/json', utf8.encode(t.toPrettyJson()));
      final loaded = await budget.loadTemplates();
      expect(loaded.first.id, t.id);
      expect(await templateFiles(), isNot(contains('${t.id}.json')), reason: 'read where it is, not copied');
      await budget.deleteTemplate(t.id);
      expect((await folder.listFiles(english)).map((f) => f.name), isNot(contains('${t.id}.json')));
      tmp.deleteSync(recursive: true);
    });

    Future<void> pumpReview(WidgetTester tester, StatementImportResult result) async {
      await tester.binding.setSurfaceSize(const Size(400, 800));
      await tester.pumpWidget(
        AppScope(
          budget: budget,
          settings: settings,
          engine: EngineController(),
          child: MaterialApp(
            localizationsDelegates: AppLocalizations.localizationsDelegates,
            supportedLocales: AppLocalizations.supportedLocales,
            locale: const Locale('de'),
            home: Builder(
              builder: (context) => Scaffold(
                body: TextButton(
                  onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => ImportReviewPage(result: result))),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    /// Real file I/O (the queue, the folder) between frames.
    Future<void> settle(WidgetTester tester) async {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
      await tester.pumpAndSettle();
    }

    Future<void> waitFor(WidgetTester tester, Finder finder) async {
      for (var i = 0; i < 50 && finder.evaluate().isEmpty; i++) {
        await settle(tester);
      }
      expect(finder, findsOneWidget);
    }

    testWidgets('review: after the import the format is offered and saved', (tester) async {
      await tester.runAsync(setUpBudget);
      await tester.runAsync(budget.sync);
      final category = budget.categories.firstWhere((c) => c.isExpense).name;
      final proposal = ProposedEntry(
        entry: BudgetEntry(date: DateTime(2026, 12, 1), category: category, description: 'Hausverwaltung Muster GmbH', amount: 850),
        confidence: 0.9,
      );
      await pumpReview(tester, StatementImportResult(proposals: [proposal], sourceDescription: 'Überweisung.pdf', learnFrom: transfer()));
      await tester.tap(find.text('1 übernehmen'));
      await waitFor(tester, find.text('Format merken?'));
      expect(find.textContaining('Auftrag erfolgreich ausgeführt'), findsOneWidget, reason: 'the template named');
      expect(find.text('1 Buchungen übernommen'), findsOneWidget, reason: 'imported before the question');
      await tester.tap(find.text('Merken'));
      await waitFor(tester, find.text('open'));
      final files = (await tester.runAsync(templateFiles))!;
      expect(files.where((n) => n.startsWith('learned-')), hasLength(1));
      expect(budget.templates.first.id, startsWith('learned-'));
      await tester.binding.setSurfaceSize(null);
      tmp.deleteSync(recursive: true);
    });

    testWidgets('review: no offer when the booked row differs from the document; "Nein" saves nothing', (tester) async {
      await tester.runAsync(setUpBudget);
      await tester.runAsync(budget.sync);
      final category = budget.categories.firstWhere((c) => c.isExpense).name;
      ProposedEntry row(String description) => ProposedEntry(
        entry: BudgetEntry(date: DateTime(2026, 12, 1), category: category, description: description, amount: 850),
        confidence: 0.9,
      );
      await pumpReview(tester, StatementImportResult(proposals: [row('Wohnung')], sourceDescription: 's', learnFrom: transfer()));
      await tester.tap(find.text('1 übernehmen'));
      await waitFor(tester, find.text('open'));
      expect(find.text('Format merken?'), findsNothing, reason: '"Wohnung" is not printed on it');

      await pumpReview(tester, StatementImportResult(proposals: [row('Hausverwaltung Muster GmbH')], sourceDescription: 's', learnFrom: transfer()));
      await tester.tap(find.text('1 übernehmen'));
      await waitFor(tester, find.text('Nein'));
      await tester.tap(find.text('Nein'));
      await waitFor(tester, find.text('open'));
      expect((await tester.runAsync(templateFiles))!.where((n) => n.startsWith('learned-')), isEmpty);
      await tester.binding.setSurfaceSize(null);
      tmp.deleteSync(recursive: true);
    });

    testWidgets('review: a corrected amount of a learned template\'s read offers to delete it', (tester) async {
      await tester.runAsync(setUpBudget);
      await tester.runAsync(budget.sync);
      final t = TemplateLearner.learn(transfer(), confirmed())!;
      await tester.runAsync(() => budget.saveTemplate(t));
      final category = budget.categories.firstWhere((c) => c.isExpense).name;
      final proposal = ProposedEntry(
        entry: BudgetEntry(date: DateTime(2026, 12, 1), category: category, description: 'Hausverwaltung Muster GmbH', amount: 850),
        confidence: 0.9,
      );
      await pumpReview(tester, StatementImportResult(proposals: [proposal], sourceDescription: 's', templateId: t.id));
      await tester.tap(find.byKey(const ValueKey('import-amount-0')));
      await tester.pumpAndSettle();
      await tester.enterText(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)), '580');
      await tester.tap(find.text('Speichern'));
      await tester.pumpAndSettle();
      expect(find.text('Gelesen mit der Vorlage ${t.name}'), findsOneWidget);
      await tester.tap(find.text('Vorlage löschen'));
      await waitFor(tester, find.text('Vorlage gelöscht'));
      expect((await tester.runAsync(templateFiles))!, isNot(contains('${t.id}.json')));
      await tester.binding.setSurfaceSize(null);
      tmp.deleteSync(recursive: true);
    });
  });
}
