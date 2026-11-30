import 'dart:convert';

import 'package:battle_client/battle_client.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

void main() {
  group(OllamaModel, () {
    late List<http.Request> requests;

    OllamaModel modelAnswering(int status, Object body) {
      requests = [];
      return OllamaModel(
        endpoint: Uri.parse('http://ollama:11434'),
        name: 'gemma4:12b',
        httpClient: MockClient((request) async {
          requests.add(request);
          return http.Response(
            body is String ? body : jsonEncode(body),
            status,
          );
        }),
      );
    }

    Map<String, Object?> reply(String content) => {
      'message': {'role': 'assistant', 'content': content},
      'load_duration': 2500000000,
      'prompt_eval_count': 1200,
      'eval_count': 80,
    };

    test('asks the chat API for JSON orders without thinking, and reads '
        'the orders, the load time and the tokens', () async {
      final model = modelAnswering(
        200,
        reply('{"orders": [{"unit": "u1", "action": "reload"}, 3]}'),
      );

      final answer = await model.orders(
        'system',
        'view',
        ModelView.answerSchema,
      );

      final sent = jsonDecode(requests.single.body) as Map<String, Object?>;
      expect(requests.single.url, Uri.parse('http://ollama:11434/api/chat'));
      expect(sent['model'], 'gemma4:12b');
      expect(sent['think'], isFalse);
      expect(sent['stream'], isFalse);
      expect(sent['format'], ModelView.answerSchema);
      expect(sent['messages'], [
        {'role': 'system', 'content': 'system'},
        {'role': 'user', 'content': 'view'},
      ]);
      expect(answer.orders, [
        {'unit': 'u1', 'action': 'reload'},
      ]);
      expect(answer.raw, contains('reload'));
      expect(answer.loadMs, 2500);
      expect(answer.promptTokens, 1200);
      expect(answer.answerTokens, 80);
      expect(model.name, 'gemma4:12b');
      model.close();
    });

    test('makes its own HTTP client when given none', () {
      OllamaModel(
        endpoint: Uri.parse('http://ollama:11434'),
        name: 'gemma4:26b',
      ).close();
    });

    test('counts nothing the server does not give', () async {
      final model = modelAnswering(200, {
        'message': {'content': '{"orders": []}'},
      });

      final answer = await model.orders(
        'system',
        'view',
        ModelView.answerSchema,
      );

      expect(answer.orders, isEmpty);
      expect(answer.loadMs, 0);
      expect(answer.promptTokens, 0);
    });

    test('throws an $OllamaModelException when the server does not answer '
        '200', () {
      final model = modelAnswering(404, 'model not found');

      expect(
        model.orders('system', 'view', ModelView.answerSchema),
        throwsA(
          isA<OllamaModelException>()
              .having((e) => e.status, 'status', 404)
              .having((e) => '$e', 'text', contains('model not found')),
        ),
      );
    });

    test('throws a $FormatException when the reply holds no message', () {
      final model = modelAnswering(200, {'error': 'busy'});

      expect(
        model.orders('system', 'view', ModelView.answerSchema),
        throwsFormatException,
      );
    });

    test('throws a $FormatException when the answer holds no orders', () {
      final model = modelAnswering(200, reply('{"moves": []}'));

      expect(
        model.orders('system', 'view', ModelView.answerSchema),
        throwsFormatException,
      );
    });
  });
}
