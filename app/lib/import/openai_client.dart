/// Minimal OpenAI Chat Completions client with JSON-schema structured output.
/// The API key never leaves the device except in this request.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

class OpenAiException implements Exception {
  OpenAiException(this.message, {this.status});
  final String message;
  final int? status;
  @override
  String toString() => message;
}

class OpenAiClient {
  OpenAiClient({required this.apiKey, required this.model, http.Client? http_, this.baseUrl = 'https://api.openai.com/v1', this.attempts = 3}) : _http = http_ ?? _defaultClient();

  /// Transport errors (connection abort, reset, timeout) are retried this
  /// many times in total; HTTP errors from the API are not.
  final int attempts;

  static http.Client _defaultClient() {
    final c = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20)
      ..idleTimeout = const Duration(seconds: 5);
    return IOClient(c);
  }

  final String apiKey;
  final String model;
  final String baseUrl;
  final http.Client _http;

  /// Reasoning models (gpt-5…, o1/o3/o4…) take only the default temperature
  /// and accept a reasoning effort instead.
  static bool isReasoningModel(String model) {
    final m = model.toLowerCase().trim();
    return m.startsWith('gpt-5') || RegExp(r'^o\d').hasMatch(m);
  }

  /// The parameter a 400 response names as unsupported ("Unsupported
  /// value: 'temperature' does not support 0.0 with this model",
  /// "Unsupported parameter: 'reasoning_effort'…"), if any.
  static String? unsupportedParameter(String message) {
    final m = RegExp(r"Unsupported (?:value|parameter): '([a-z_]+)'").firstMatch(message);
    return m?.group(1);
  }

  /// Returns the parsed JSON object the model produced for [schema].
  Future<Map<String, dynamic>> completeJson({required String system, required String user, required Map<String, dynamic> schema, String schemaName = 'result', double temperature = 0}) async {
    final body = <String, dynamic>{
      'model': model,
      // A fixed temperature keeps answers repeatable where the model allows
      // one; reasoning models are kept short instead.
      if (isReasoningModel(model)) 'reasoning_effort': 'low' else 'temperature': temperature,
      'messages': [
        {'role': 'system', 'content': system},
        {'role': 'user', 'content': user},
      ],
      'response_format': {
        'type': 'json_schema',
        'json_schema': {'name': schemaName, 'strict': true, 'schema': schema},
      },
    };
    var res = await _post(body);
    // A parameter this model does not take (a new model, a renamed
    // option): drop it once and ask again rather than fail the import.
    if (res.statusCode == 400) {
      final param = unsupportedParameter(_errorMessage(res));
      if (param != null && body.containsKey(param) && param != 'model' && param != 'messages') {
        body.remove(param);
        res = await _post(body);
      }
    }
    if (res.statusCode != 200) throw OpenAiException('OpenAI ${res.statusCode}: ${_errorMessage(res)}', status: res.statusCode);
    final json = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
    final choices = json['choices'] as List<dynamic>?;
    if (choices == null || choices.isEmpty) throw OpenAiException('OpenAI returned no choices');
    final message = choices.first['message'] as Map<String, dynamic>;
    if (message['refusal'] != null) throw OpenAiException('OpenAI refused: ${message['refusal']}');
    final content = message['content'];
    if (content is! String) throw OpenAiException('OpenAI returned no content');
    try {
      return jsonDecode(content) as Map<String, dynamic>;
    } catch (e) {
      throw OpenAiException('OpenAI returned invalid JSON: $e');
    }
  }

  static String _errorMessage(http.Response res) {
    try {
      return (jsonDecode(utf8.decode(res.bodyBytes))['error']['message'] as String?) ?? res.body;
    } catch (_) {
      return res.body;
    }
  }

  /// One request, transport errors retried ([attempts]); HTTP errors returned.
  Future<http.Response> _post(Map<String, dynamic> body) async {
    final encoded = jsonEncode(body);
    http.Response? res;
    Object? last;
    for (var attempt = 1; attempt <= attempts; attempt++) {
      try {
        res = await _http
            .post(
              Uri.parse('$baseUrl/chat/completions'),
              // A fresh connection per request: Android drops idle sockets
              // ("software caused connection abort") between long calls.
              headers: {'Authorization': 'Bearer $apiKey', 'Content-Type': 'application/json', 'Connection': 'close'},
              body: encoded,
            )
            .timeout(const Duration(seconds: 120));
        break;
      } on SocketException catch (e) {
        last = e;
      } on HttpException catch (e) {
        last = e;
      } on TimeoutException catch (e) {
        last = e;
      } on http.ClientException catch (e) {
        last = e;
      }
      if (attempt < attempts) await Future<void>.delayed(Duration(seconds: 2 * attempt));
    }
    if (res == null) throw OpenAiException('OpenAI request failed after $attempts attempts: $last');
    return res;
  }
}
