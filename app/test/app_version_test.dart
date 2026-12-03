import 'package:az_budget/l10n/app_localizations.dart';
import 'package:az_budget/storage/app_version.dart';
import 'package:az_budget/ui/settings_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const channel = MethodChannel('dev.artiz.az_budget/app');

void answer(Map<String, String>? version) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
    channel,
    version == null ? null : (call) async => call.method == 'version' ? version : throw MissingPluginException(),
  );
  AppVersion.reset();
}

Future<void> pumpTile(WidgetTester tester, String locale) async {
  await tester.pumpWidget(MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    locale: Locale(locale),
    home: const Scaffold(body: AppVersionTile()),
  ));
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() => answer(null));

  test('name and build number; without a build number the name alone', () {
    expect(AppVersion.format('1.1.8', '412'), '1.1.8 (412)');
    expect(AppVersion.format('1.1.8', ''), '1.1.8');
    expect(AppVersion.format('1.1.8', '0'), '1.1.8');
    expect(AppVersion.format('', '412'), isNull);
    expect(AppVersion.format(null, null), isNull);
  });

  testWidgets('Settings shows the installed version', (tester) async {
    answer({'name': '1.1.8', 'code': '412'});
    await pumpTile(tester, 'de');
    expect(find.text('Version'), findsOneWidget);
    expect(find.text('1.1.8 (412)'), findsOneWidget);
  });

  testWidgets('no version from the platform (tests, desktop): no tile', (tester) async {
    answer(null);
    await pumpTile(tester, 'ru');
    expect(find.byType(ListTile), findsNothing);
  });
}
