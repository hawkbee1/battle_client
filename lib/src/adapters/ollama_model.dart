import 'dart:convert';

import 'package:battle_client/src/agent/order_model.dart';
import 'package:http/http.dart' as http;

/// {@template ollama_model_exception}
/// Ollama answered [status] with [body] instead of orders.
/// {@endtemplate}
final class OllamaModelException implements Exception {
  /// {@macro ollama_model_exception}
  const new(this.status, this.body);

  /// The HTTP status.
  final int status;

  /// What it answered.
  final String body;

  @override
  String toString() => 'OllamaModelException($status: $body)';
}

/// {@template ollama_model}
/// The model [name] of the Ollama server at [endpoint], asked for orders
/// as JSON that follows [schema] (the adapter of [OrderModel]). Thinking is
/// off: the night trials of 2026-11-29 decided in about 9 s without it.
/// {@endtemplate}
final class OllamaModel implements OrderModel {
  /// {@macro ollama_model}
  new({
    required this.endpoint,
    required this.name,
    http.Client? httpClient,
    this.timeout = const Duration(minutes: 5),
  }) : _http = httpClient ?? http.Client();

  /// The Ollama server, such as `http://localhost:11434`.
  final Uri endpoint;

  @override
  final String name;

  /// How long it waits for an answer, loading the model included.
  final Duration timeout;

  final http.Client _http;

  /// The shape of an answer: at most one order per unit.
  static const Map<String, Object?> schema = {
    'type': 'object',
    'properties': {
      'orders': {
        'type': 'array',
        'items': {
          'type': 'object',
          'properties': {
            'unit': {'type': 'string'},
            'action': {
              'type': 'string',
              'enum': ['move', 'fire', 'capture', 'reload', 'wait'],
            },
            'x': {'type': 'number'},
            'y': {'type': 'number'},
            'target': {'type': 'string'},
          },
          'required': ['unit', 'action'],
        },
      },
    },
    'required': ['orders'],
  };

  /// Throws an [OllamaModelException] when the server does not answer 200,
  /// and a `FormatException` when the answer holds no orders.
  @override
  Future<ModelAnswer> orders(String system, String view) async {
    final response = await _http
        .post(
          endpoint.resolve('/api/chat'),
          headers: const {'content-type': 'application/json'},
          body: jsonEncode({
            'model': name,
            'stream': false,
            'think': false,
            'format': schema,
            'options': {
              'temperature': 0.3,
              'num_ctx': 8192,
              'num_predict': 600,
            },
            'messages': [
              {'role': 'system', 'content': system},
              {'role': 'user', 'content': view},
            ],
          }),
        )
        .timeout(timeout);
    final body = utf8.decode(response.bodyBytes);
    if (response.statusCode != 200) {
      throw OllamaModelException(response.statusCode, body);
    }
    final reply = jsonDecode(body) as Map<String, Object?>;
    final content = (reply['message']! as Map)['content']! as String;
    final orders = switch (jsonDecode(content)) {
      {'orders': final List<Object?> orders} => [
        for (final order in orders)
          if (order is Map<String, Object?>) order,
      ],
      _ => throw FormatException('no orders', content),
    };
    int ms(String key) => ((reply[key] as num?) ?? 0) ~/ 1000000;
    int count(String key) => (reply[key] as num?)?.toInt() ?? 0;
    return ModelAnswer(
      raw: content,
      orders: orders,
      loadMs: ms('load_duration'),
      promptTokens: count('prompt_eval_count'),
      answerTokens: count('eval_count'),
    );
  }

  @override
  void close() => _http.close();
}
