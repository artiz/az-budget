import 'package:az_budget/import/openai_models.dart';
import 'package:az_budget/storage/app_settings.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('gpt-5-mini is retired, with dated snapshots; the default is not', () {
    expect(isRetiredOpenAiModel('gpt-5-mini'), isTrue);
    expect(isRetiredOpenAiModel(' GPT-5-mini-2025-08-07 '), isTrue);
    expect(isRetiredOpenAiModel('gpt-4.1-mini'), isFalse);
    expect(isRetiredOpenAiModel(defaultOpenAiModel), isFalse);
    expect(defaultOpenAiModel, recommendedOpenAiModel);
  });

  test('without a model list the known successor comes first', () {
    expect(replacementsFor('gpt-5-mini'), [recommendedOpenAiModel, cheapestOpenAiModel]);
    expect(replacementsFor('gpt-5-nano'), [cheapestOpenAiModel, recommendedOpenAiModel]);
    expect(replacementsFor(recommendedOpenAiModel), [cheapestOpenAiModel], reason: 'the rejected model is never proposed again');
  });

  test('with a model list only available models are proposed', () {
    expect(replacementsFor('gpt-5-mini', available: ['gpt-6-luna', 'gpt-6.1-terra', 'gpt-4o']), [recommendedOpenAiModel, cheapestOpenAiModel]);
    expect(replacementsFor('gpt-5-mini', available: ['gpt-6-luna']), [cheapestOpenAiModel]);
    expect(replacementsFor('gpt-5-mini', available: ['gpt-4o', 'whisper-1']), isEmpty);
    expect(replacementsFor('gpt-5-mini', available: const []), isEmpty);
  });

  test('a missing version falls back to the newest of its family', () {
    expect(
      replacementsFor('gpt-5-mini', available: ['gpt-6-terra', 'gpt-6.2-terra', 'gpt-6.2-terra-2026-11-01', 'gpt-6-luna', 'gpt-6.10-terra']),
      ['gpt-6.10-terra', 'gpt-6-luna'],
      reason: 'versions compare numerically, dated snapshots are skipped',
    );
  });
}
