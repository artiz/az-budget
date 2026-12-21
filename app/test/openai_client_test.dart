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
    expect(OpenAiClient.isReasoningModel('gpt-6.1-terra'), isTrue);
    expect(OpenAiClient.isReasoningModel('gpt-10-luna'), isTrue);
    expect(OpenAiClient.isReasoningModel('gpt-4o-mini'), isFalse);
    expect(OpenAiClient.isReasoningModel('gpt-4.1-mini'), isFalse);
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

  test('a retired or unknown model is reported as unavailable, not retried', () async {
    for (final (status, code, message) in [
      (404, 'model_not_found', 'The model `gpt-5-mini` does not exist or you do not have access to it.'),
      (400, null, 'The model gpt-5-mini has been deprecated.'),
      (404, null, 'The model `gpt-5-mini` has been retired.'),
    ]) {
      var calls = 0;
      final mock = MockClient((req) async {
        calls++;
        return http.Response(jsonEncode({'error': {'message': message, 'type': 'invalid_request_error', 'code': code}}), status);
      });
      await expectLater(
        _call(OpenAiClient(apiKey: 'k', model: 'gpt-5-mini', http_: mock)),
        throwsA(isA<OpenAiModelUnavailableException>().having((e) => e.model, 'model', 'gpt-5-mini').having((e) => e.status, 'status', status)),
      );
      expect(calls, 1, reason: message);
    }
  });

  test('other errors are not taken for an unavailable model', () {
    bool unavailable(int status, String message, [String? code]) => OpenAiClient.isModelUnavailable(status: status, code: code, message: message);
    expect(unavailable(400, "Unsupported value: 'temperature' does not support 0.0 with this model. Only the default (1) value is supported."), isFalse);
    expect(unavailable(400, "Unsupported parameter: 'reasoning_effort' is not supported with this model."), isFalse);
    expect(unavailable(401, 'Incorrect API key provided.', 'invalid_api_key'), isFalse);
    expect(unavailable(429, 'Rate limit reached for model gpt-6.1-terra.', 'rate_limit_exceeded'), isFalse);
    expect(unavailable(500, 'The model gpt-6.1-terra is currently overloaded.'), isFalse);
  });

  test('the model list is read from GET /models', () async {
    final mock = MockClient((req) async {
      expect(req.method, 'GET');
      expect(req.url.path, '/v1/models');
      expect(req.headers['Authorization'], 'Bearer k');
      return http.Response(jsonEncode({'object': 'list', 'data': [{'id': 'gpt-6-luna'}, {'id': 'gpt-6.1-terra'}]}), 200);
    });
    expect(await OpenAiClient(apiKey: 'k', model: 'x', http_: mock).listModels(), ['gpt-6-luna', 'gpt-6.1-terra']);
    final denied = MockClient((req) async => _error('Incorrect API key provided.'));
    await expectLater(OpenAiClient(apiKey: 'k', model: 'x', http_: denied).listModels(), throwsA(isA<OpenAiException>()));
  });
}
