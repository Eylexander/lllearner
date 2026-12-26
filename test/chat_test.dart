import 'package:flutter_test/flutter_test.dart';
import 'package:lllearner/chat.dart';

void main() {
  test('replyText', () {
    final ok = {
      'stop_reason': 'end_turn',
      'content': [
        {'type': 'thinking', 'thinking': ''},
        {'type': 'text', 'text': '你好'},
        {'type': 'text', 'text': ' !'},
      ],
    };
    expect(replyText(200, ok), '你好 !');
    expect(
      () => replyText(401, {
        'error': {'message': 'invalid x-api-key'},
      }),
      throwsA(startsWith('Clé API refusée')),
    );
    expect(() => replyText(529, {}), throwsA(contains('surchargé')));
    expect(() => replyText(200, {'stop_reason': 'refusal', 'content': []}), throwsA(contains('refusé')));
  });
}
