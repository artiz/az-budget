import 'dart:io';

import 'package:az_budget/app.dart';
import 'package:az_budget/budget/budget_service.dart';
import 'package:az_budget/l10n/app_localizations.dart';
import 'package:az_budget/ocr/engine_controller.dart';
import 'package:az_budget/storage/app_settings.dart';
import 'package:az_budget/ui/overview_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'budget_service_test.dart' show FakeFolder;

void main() {
  testWidgets('expanding a row or a sync keeps the scroll position, also in a year that is not the loaded one', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final settings = (await tester.runAsync(AppSettings.load))!;
    await tester.runAsync(() => settings.setFolder('tree', 'Budget'));
    final tmp = Directory.systemTemp.createTempSync('azscroll');
    final bytes = File('test/fixtures/budget_small.xlsx').readAsBytesSync();
    final folder = FakeFolder(bytes);
    // A 2025 file for the previous-year column, which a sync reads anew.
    folder.files['f0'] = bytes;
    folder.names['f0'] = 'Budget 2025.xlsx';
    folder.modified['f0'] = DateTime(2025, 12, 31);
    // New Year: 2027 is the loaded year, 2026 holds the bookings.
    final budget = BudgetService(folder: folder, settings: settings, queueDir: tmp, clock: () => DateTime(2027, 1, 2));
    await tester.runAsync(budget.sync);
    folder.createdName = 'Budget 2027.xlsx';
    await tester.runAsync(() => budget.createYearFile(2027));
    expect(budget.year, 2027);

    await tester.binding.setSurfaceSize(const Size(400, 800));
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      locale: const Locale('de'),
      home: AppScope(budget: budget, settings: settings, engine: EngineController(), child: OverviewPage(budget: budget)),
    ));
    await tester.pumpAndSettle();

    // Year menu → 2026, month menu → "Jahr".
    await tester.tap(find.byType(DropdownButton<int>).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('2026').last);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(DropdownButton<int>).last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Jahr').last);
    await tester.runAsync(() => Future<void>.delayed(const Duration(seconds: 1)));
    await tester.pumpAndSettle();

    final list = find.byType(Scrollable).first;
    ScrollPosition position() => tester.state<ScrollableState>(list).position;
    await tester.drag(list, const Offset(0, -900));
    await tester.pumpAndSettle();
    final before = position().pixels;
    expect(before, greaterThan(300), reason: 'scrolled down to the category table');

    // Expand a category row now on screen, then close it again.
    final row = find.text('Wohnen').hitTestable();
    expect(row, findsOneWidget);
    await tester.tap(row);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pumpAndSettle();
    expect(find.text('Nach Monat (antippen öffnet den Monat)'), findsOneWidget, reason: 'the row opened');
    expect(position().pixels, closeTo(before, 1), reason: 'no jump to the top');
    await tester.tap(find.text('Wohnen').hitTestable());
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pumpAndSettle();
    expect(position().pixels, closeTo(before, 1));

    // A sync (pull to refresh, a saved booking) re-reads the other years:
    // the list must not lose its place either.
    final sync = budget.sync();
    await tester.pump();
    expect(position().pixels, closeTo(before, 1), reason: 'while the sync runs');
    await tester.runAsync(() => sync);
    await tester.runAsync(() => Future<void>.delayed(const Duration(seconds: 1)));
    await tester.pumpAndSettle();
    expect(position().pixels, closeTo(before, 1), reason: 'after the sync');

    await tester.binding.setSurfaceSize(null);
    tmp.deleteSync(recursive: true);
  });
}
