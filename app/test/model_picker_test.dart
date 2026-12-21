import 'package:az_budget/import/openai_models.dart';
import 'package:az_budget/l10n/app_localizations.dart';
import 'package:az_budget/ui/model_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Opens [show] from a button and returns what it completes with.
Future<String?> _run(WidgetTester tester, Future<String?> Function(BuildContext) show, Future<void> Function() interact) async {
  String? result = 'not completed';
  await tester.pumpWidget(MaterialApp(
    locale: const Locale('en'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Builder(builder: (context) => TextButton(onPressed: () async => result = await show(context), child: const Text('open'))),
  ));
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
  await interact();
  await tester.pumpAndSettle();
  return result;
}

void main() {
  testWidgets('the picker offers the proposed models and a retired current one', (tester) async {
    final picked = await _run(tester, (c) => pickOpenAiModel(c, current: 'gpt-5-mini'), () async {
      expect(find.text(recommendedOpenAiModel), findsOneWidget);
      expect(find.text('Recommended'), findsOneWidget);
      expect(find.text(cheapestOpenAiModel), findsOneWidget);
      expect(find.text('gpt-5-mini'), findsOneWidget, reason: 'the current model stays visible');
      await tester.tap(find.text(cheapestOpenAiModel));
    });
    expect(picked, cheapestOpenAiModel);
  });

  testWidgets('another model can be typed; cancel changes nothing', (tester) async {
    final typed = await _run(tester, (c) => pickOpenAiModel(c, current: recommendedOpenAiModel), () async {
      await tester.tap(find.text('Other model…'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), '  gpt-6.2-sol ');
      await tester.tap(find.text('Save'));
    });
    expect(typed, 'gpt-6.2-sol');
    final cancelled = await _run(tester, (c) => pickOpenAiModel(c, current: recommendedOpenAiModel), () => tester.tap(find.text('Cancel')));
    expect(cancelled, isNull);
  });

  testWidgets('a rejected model gets replacements even without the model list', (tester) async {
    // Tests have no network: the list fails and the known names are proposed.
    final picked = await _run(tester, (c) => proposeReplacementModel(c, model: 'gpt-5-mini', apiKey: 'k'), () async {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
      await tester.pumpAndSettle();
      expect(find.textContaining('gpt-5-mini'), findsOneWidget);
      expect(find.text(recommendedOpenAiModel), findsOneWidget);
      await tester.tap(find.text(recommendedOpenAiModel));
    });
    expect(picked, recommendedOpenAiModel);
  });
}
