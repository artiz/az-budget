import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:az_budget/app.dart';
import 'package:az_budget/budget/budget_file.dart';
import 'package:az_budget/budget/budget_service.dart';
import 'package:az_budget/import/exchange_rates.dart';
import 'package:az_budget/import/pdf_images.dart';
import 'package:az_budget/import/statement_import.dart';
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

/// NBRB: 1 EUR = 3.2983 BYN on any day; ECB: 1 USD = 0.91266 EUR.
MockClient rateServer({List<Uri>? calls, bool down = false}) => MockClient((req) async {
      calls?.add(req.url);
      if (down) return http.Response('unavailable', 503);
      if (req.url.host == 'api.nbrb.by') {
        expect(req.url.path, '/exrates/rates/EUR');
        return http.Response(jsonEncode({'Cur_Abbreviation': 'EUR', 'Cur_Scale': 1, 'Cur_OfficialRate': 3.2983}), 200);
      }
      if (req.url.host == 'api.frankfurter.dev') {
        return http.Response(
          jsonEncode({
            'base': req.url.queryParameters['base'],
            'rates': {'EUR': 0.91266},
          }),
          200,
        );
      }
      return http.Response('?', 404);
    });

/// A model answer for one payment in [currency] (a payment check).
Map<String, dynamic> oneRow({double amount = 180, String currency = 'BYN', String description = 'Deutsch Marina'}) => {
      'notes': '',
      'rows': [
        {
          'date': '2026-11-28',
          'category': 'Schulung',
          'description': description,
          'amount': amount,
          'currency': currency,
          'note': '',
          'confidence': 0.8,
          'alternatives': [],
          'question': '',
          'skip_reason': '',
          'source': 'Сумма 180.00 BYN',
        },
      ],
    };

void main() {
  const categories = [
    BudgetCategory(name: 'Schulung', type: CategoryType.expense),
    BudgetCategory(name: 'Business', type: CategoryType.expense),
    BudgetCategory(name: 'Einnahmen', type: CategoryType.income),
  ];

  StatementImporter importer({List<BudgetEntry> existing = const [], http.Client? rates}) => StatementImporter(
        client: null,
        categories: categories,
        existing: existing,
        now: DateTime(2026, 11, 30),
        rates: ExchangeRates(client: rates ?? rateServer()),
      );

  test('the prompt asks for the currency and knows single payment confirmations', () {
    final p = importer().systemPrompt();
    expect(p, contains('the budget is kept in EUR'));
    expect(p, contains('Never convert amounts yourself'));
    expect(p, contains('ONE payment confirmation'));
    final item = (StatementImporter.schema()['properties'] as Map)['rows']['items'] as Map;
    expect((item['required'] as List), contains('currency'));
    expect((item['required'] as List).length, (item['properties'] as Map).length, reason: 'strict schema');
  });

  test('a payment in BYN is converted at the NBRB rate of its day, the original in the note', () async {
    final calls = <Uri>[];
    final imp = importer(rates: rateServer(calls: calls));
    final r = imp.parseResponse(oneRow(), sourceDescription: 'paymentCheck.pdf');
    final p0 = r.proposals.single;
    expect((p0.foreignAmount, p0.foreignCurrency), (180.0, 'BYN'));
    await imp.convertForeign(r.proposals);
    final p = r.proposals.single;
    expect(p.entry.amount, 54.57, reason: '180 / 3.2983');
    expect(p.entry.note, '180 BYN · 1 EUR = 3,2983 BYN (NBRB)');
    expect(p.question, '180 BYN → EUR', reason: 'the review shows the conversion');
    expect(p.amountMissing, isFalse);
    expect(p.defaultSelected, isTrue);
    expect(calls.single.queryParameters['ondate'], '2026-11-28');
  });

  test('a USD payment goes through the ECB rate; EUR is left alone', () async {
    final imp = importer();
    final usd = imp.parseResponse(oneRow(amount: 20, currency: 'usd', description: 'App Store'), sourceDescription: 's');
    await imp.convertForeign(usd.proposals);
    expect(usd.proposals.single.entry.amount, 18.25);
    expect(usd.proposals.single.entry.note, contains('(ECB)'));
    final eur = imp.parseResponse(oneRow(amount: 57.5, currency: 'EUR', description: 'WKO Beitrag'), sourceDescription: 's');
    expect(eur.proposals.single.foreignCurrency, isNull);
    expect(eur.proposals.single.entry.amount, 57.5);
    // A model that leaves the currency out means the budget's.
    final none = imp.parseResponse(oneRow(currency: ''), sourceDescription: 's');
    expect(none.proposals.single.foreignCurrency, isNull);
  });

  test('without a rate the amount is left for the user, the row unselected', () async {
    final imp = importer(rates: rateServer(down: true));
    final r = imp.parseResponse(oneRow(), sourceDescription: 's');
    await imp.convertForeign(r.proposals);
    final p = r.proposals.single;
    expect(p.amountMissing, isTrue);
    expect(p.entry.amount, 0);
    expect(p.entry.note, '180 BYN');
    expect(p.question, 'EUR? (180 BYN)');
    expect(p.needsReview, isTrue);
    expect(p.defaultSelected, isFalse);
  });

  test('a payment booked by hand at the bank\'s rate is found by its note', () async {
    // The owner booked 54,96 € with the note "180 BYN"; the official rate gives 54,57 €.
    final booked = BudgetEntry(date: DateTime(2026, 11, 28), category: 'Schulung', description: 'Deutsch Marina', amount: 54.96, note: '180 BYN');
    final imp = importer(existing: [booked]);
    final r = imp.parseResponse(oneRow(), sourceDescription: 's');
    await imp.convertForeign(r.proposals);
    StatementImporter.markDuplicates(r.proposals, [booked]);
    expect(r.proposals.single.duplicateOf, same(booked));
    expect(r.proposals.single.defaultSelected, isFalse);
    // Another amount in the note is not a match ("1180 BYN", "18 BYN").
    final other = BudgetEntry(date: DateTime(2026, 11, 28), category: 'Schulung', description: 'x', amount: 9, note: '1180 BYN, 18 BYN');
    StatementImporter.markDuplicates(r.proposals, [other]);
    expect(r.proposals.single.duplicateOf, isNull);
  });

  test('rates: BYN both ways, cached per day, same currency is 1', () async {
    final calls = <Uri>[];
    final rates = ExchangeRates(client: rateServer(calls: calls));
    final toEur = await rates.rate('BYN', 'EUR', DateTime(2026, 11, 28));
    expect(toEur.rate, closeTo(1 / 3.2983, 1e-9));
    final toByn = await rates.rate('eur', 'byn', DateTime(2026, 11, 28));
    expect(toByn.rate, closeTo(3.2983, 1e-9));
    await rates.rate('BYN', 'EUR', DateTime(2026, 11, 28));
    expect(calls, hasLength(2), reason: 'the second BYN→EUR of the day comes from the cache');
    expect((await rates.rate('EUR', 'EUR', DateTime(2026))).rate, 1);
    expect(currencyCodeFor('€'), 'EUR');
    expect(currencyCodeFor('Br'), 'BYN');
    expect(currencyCodeFor('chf'), 'CHF');
    expect(currencyCodeFor('?'), 'EUR');
  });

  test('PDF images: the page JPEG of a picture-only PDF, logos and other streams left out', () {
    // A synthetic stand-in for a banking app's "Transaktion" printout.
    final page = Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xE0, ...List.filled(500, 0x41), 0xFF, 0xD9]);
    final logo = Uint8List.fromList([0xFF, 0xD8, 1, 2, 3, 0xFF, 0xD9]);
    final pdf = BytesBuilder()
      ..add(latin1.encode('%PDF-1.6\n1 0 obj\n<< /Type /Catalog >>\nendobj\n'))
      ..add(latin1.encode('5 0 obj\n<< /Type /XObject /Subtype /Image /Width 64 /Height 64 /Filter /DCTDecode /Length ${logo.length} >>\nstream\n'))
      ..add(logo)
      ..add(latin1.encode('\nendstream\nendobj\n'))
      ..add(latin1.encode('6 0 obj\n<< /Length 12 /Filter /FlateDecode >>\nstream\nxxxxxxxxxxxx\nendstream\nendobj\n'))
      ..add(latin1.encode('7 0 obj\n<</Type/XObject/Subtype/Image/Width 1280/Height 875/ColorSpace/DeviceRGB/BitsPerComponent 8/Filter/DCTDecode/Length 8 0 R>>\nstream\r\n'))
      ..add(page)
      ..add(latin1.encode('\r\nendstream\nendobj\n%%EOF\n'));
    final images = PdfImages.jpegs(pdf.toBytes());
    expect(images, hasLength(1), reason: 'the 64 px logo and the content stream are not pages');
    expect(images.single.bytes, page);
    expect((images.single.width, images.single.height), (1280, 875));
    expect(PdfImages.jpegs(Uint8List.fromList(latin1.encode('%PDF-1.4\n%%EOF'))), isEmpty);
  });

  testWidgets('review: a row without an amount asks for it before it can be imported', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final settings = (await tester.runAsync(AppSettings.load))!;
    await tester.runAsync(() => settings.setFolder('tree', 'Budget'));
    final tmp = Directory.systemTemp.createTempSync('azreview');
    final budget = BudgetService(folder: FakeFolder(File('test/fixtures/budget_small.xlsx').readAsBytesSync()), settings: settings, queueDir: tmp, clock: () => DateTime(2026, 11, 30));
    await tester.runAsync(budget.sync);
    final category = budget.categories.firstWhere((c) => c.isExpense).name;
    final proposal = ProposedEntry(
      entry: BudgetEntry(date: DateTime(2026, 11, 28), category: category, description: 'Deutsch Marina', amount: 0, note: '180 BYN'),
      confidence: 0.8,
      question: 'EUR? (180 BYN)',
      foreignAmount: 180,
      foreignCurrency: 'BYN',
      amountMissing: true,
    );
    await tester.binding.setSurfaceSize(const Size(400, 800));
    await tester.pumpWidget(AppScope(
      budget: budget,
      settings: settings,
      engine: EngineController(),
      child: MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('de'),
        home: ImportReviewPage(result: StatementImportResult(proposals: [proposal], sourceDescription: 'paymentCheck.pdf')),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Betrag eingeben'), findsOneWidget, reason: 'the amount is missing');
    expect(find.text('0 übernehmen'), findsOneWidget, reason: 'not selected');
    // Ticking it opens the amount: the original currency is shown as help.
    await tester.tap(find.byType(Checkbox));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsOneWidget);
    expect(find.text('180 BYN'), findsOneWidget);
    await tester.enterText(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)), '54,96');
    await tester.tap(find.text('Speichern'));
    await tester.pumpAndSettle();
    expect(find.text('Betrag eingeben'), findsNothing);
    expect(find.text('54,96 €'), findsOneWidget);
    expect(find.text('1 übernehmen'), findsOneWidget, reason: 'selected once it has an amount');
    await tester.binding.setSurfaceSize(null);
    tmp.deleteSync(recursive: true);
  });
}
