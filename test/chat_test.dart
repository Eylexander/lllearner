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
      throwsA('invalid x-api-key'),
    );
    expect(() => replyText(529, {}), throwsA('Erreur HTTP 529'));
    expect(() => replyText(200, {'stop_reason': 'refusal', 'content': []}), throwsA(contains('refusé')));
  });
}
