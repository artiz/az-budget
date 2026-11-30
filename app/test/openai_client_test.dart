import 'dart:convert';

import 'package:az_budget/import/openai_client.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:flutter_test/flutter_test.dart';

http.Response _ok() => http.Response(
      jsonEncode({
        'choices': [
          {
            'message': {'content': '{"rows": []}'},
          },
        ],
      }),
      200,
    );

http.Response _error(String message) => http.Response(
      jsonEncode({
        'error': {'message': message, 'type': 'invalid_request_error'},
      }),
      400,
    );

Future<Map<String, dynamic>> _call(OpenAiClient c) => c.completeJson(system: 's', user: 'u', schema: const {'type': 'object'});

void main() {
  test('reasoning models get no temperature, others a fixed one', () async {
    final bodies = <Map<String, dynamic>>[];
    MockClient mock() => MockClient((req) async {
          bodies.add(jsonDecode(req.body) as Map<String, dynamic>);
          return _ok();
        });
    await _call(OpenAiClient(apiKey: 'k', model: 'gpt-5-mini', http_: mock()));
    await _call(OpenAiClient(apiKey: 'k', model: 'o4-mini', http_: mock()));
    await _call(OpenAiClient(apiKey: 'k', model: 'gpt-4.1-mini', http_: mock()));
    expect(bodies[0].containsKey('temperature'), isFalse, reason: 'gpt-5-mini takes only the default');
    expect(bodies[0]['reasoning_effort'], 'low');
    expect(bodies[1].containsKey('temperature'), isFalse);
    expect(bodies[2]['temperature'], 0);
    expect(bodies[2].containsKey('reasoning_effort'), isFalse);
    expect(OpenAiClient.isReasoningModel('GPT-5'), isTrue);
    expect(OpenAiClient.isReasoningModel('gpt-4o-mini'), isFalse);
  });

  test('a parameter the model rejects is dropped once and the request repeated', () async {
    final bodies = <Map<String, dynamic>>[];
    final mock = MockClient((req) async {
      final body = jsonDecode(req.body) as Map<String, dynamic>;
      bodies.add(body);
      // The error seen with gpt-5-mini before this fix, from an unknown model here.
      if (body.containsKey('temperature')) return _error("Unsupported value: 'temperature' does not support 0.0 with this model. Only the default (1) value is supported.");
      return _ok();
    });
    final json = await _call(OpenAiClient(apiKey: 'k', model: 'future-model', http_: mock));
    expect(json['rows'], isEmpty);
    expect(bodies, hasLength(2));
    expect(bodies[1].containsKey('temperature'), isFalse);
    expect(bodies[1]['model'], 'future-model');
  });

  test('other errors are reported, not retried', () async {
    var calls = 0;
    final mock = MockClient((req) async {
      calls++;
      return _error('Incorrect API key provided.');
    });
    await expectLater(_call(OpenAiClient(apiKey: 'k', model: 'gpt-5-mini', http_: mock)), throwsA(isA<OpenAiException>().having((e) => e.message, 'message', 'OpenAI 400: Incorrect API key provided.')));
    expect(calls, 1);
    expect(OpenAiClient.unsupportedParameter("Unsupported parameter: 'reasoning_effort' is not supported with this model."), 'reasoning_effort');
    expect(OpenAiClient.unsupportedParameter('Incorrect API key provided.'), isNull);
  });
}
