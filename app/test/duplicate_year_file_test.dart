import 'dart:io';

import 'package:az_budget/budget/budget_service.dart';
import 'package:az_budget/storage/app_settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'budget_service_test.dart' show FakeFolder;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('two "Budget 2026.xlsx": the one changed last is used, whatever the listing order, and the duplicate is reported', () async {
    final bytes = File('test/fixtures/budget_small.xlsx').readAsBytesSync();
    for (final olderFirst in [true, false]) {
      SharedPreferences.setMockInitialValues({});
      final settings = await AppSettings.load();
      await settings.setFolder('tree', 'Budget');
      final tmp = await Directory.systemTemp.createTemp('azdup');
      // The real file (changed today) and a second one created on Nov 21
      // while the cloud's folder list was incomplete.
      final folder = FakeFolder(bytes)
        ..files.clear()
        ..names.clear();
      void add(String uri, DateTime modified) {
        folder.files[uri] = bytes;
        folder.names[uri] = 'Budget 2026.xlsx';
        folder.modified[uri] = modified;
      }

      if (olderFirst) {
        add('stray', DateTime(2026, 11, 21));
        add('real', DateTime(2026, 12, 1, 9, 23));
      } else {
        add('real', DateTime(2026, 12, 1, 9, 23));
        add('stray', DateTime(2026, 11, 21));
      }
      final budget = BudgetService(folder: folder, settings: settings, queueDir: tmp, clock: () => DateTime(2026, 12, 1));
      await budget.sync();
      expect(budget.yearFiles.single.entry.uri, 'real', reason: 'olderFirst=$olderFirst');
      expect(budget.duplicateYears, {2026});
      expect(folder.deleted, isEmpty, reason: 'nothing is removed by the app');
      await tmp.delete(recursive: true);
    }
  });

  test('one file per year: nothing reported', () async {
    SharedPreferences.setMockInitialValues({});
    final settings = await AppSettings.load();
    await settings.setFolder('tree', 'Budget');
    final tmp = await Directory.systemTemp.createTemp('azdup1');
    final budget = BudgetService(folder: FakeFolder(File('test/fixtures/budget_small.xlsx').readAsBytesSync()), settings: settings, queueDir: tmp, clock: () => DateTime(2026, 12, 1));
    await budget.sync();
    expect(budget.duplicateYears, isEmpty);
    await tmp.delete(recursive: true);
  });
}
