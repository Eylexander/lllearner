import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lllearner/course.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  test('rules and filters: the evaluated sentences', () {
    final rows = (jsonDecode(File('test/correction_fixture.json').readAsStringSync()) as Map)['rows'] as List;
    expect(rows, hasLength(224));
    var missed = 0, falseAlarms = 0;
    for (final [String lang, String error, String sentence, rule, String m1, f1, String m2, f2] in rows.cast<List>()) {
      final c = courseById(lang).local;
      expect(c.findError(sentence), rule, reason: sentence);
      expect(c.filter(sentence, m1)?.error, f1, reason: '$sentence → $m1');
      expect(c.filter(sentence, m2)?.error, f2, reason: '$sentence → $m2');
      final shown = f1 ?? rule;
      if (error.isEmpty && shown != null) falseAlarms++;
      if (error.isNotEmpty && shown == null) missed++;
      if (shown != null) expect(shown, error, reason: sentence); // never the wrong explanation
    }
    expect((missed, falseAlarms), (17, 0));
  });

  test('correct sentences are not flagged', () {
    for (final (lang, sentence) in [
      ('man', '這是我第二次來台灣。'),
      ('man', '一年有十二個月。'),
      ('man', '你知道他是誰嗎？'),
      ('man', '這是一個美好的晚上。'),
      ('kor', '내일 만나기로 했어요.'),
      ('kor', '어제 산 책이에요.'),
      ('kor', '감기가 곧 나을 거예요.'),
    ]) {
      expect(courseById(lang).local.findError(sentence), isNull, reason: sentence);
    }
    final man = courseById('man').local, kor = courseById('kor').local;
    expect(man.filter('你有什麼問題嗎？', '你有什麼問題？'), isNull);
    expect(man.filter('圖書館在哪裡嗎？', '圖書館在哪裡？')?.error, 'ma_interrogatif');
    expect(kor.filter('저는 커피가 좋아요.', '저는 커피를 좋아요.'), isNull);
    expect(kor.filter('저는 커피가 좋아해요.', '저는 커피를 좋아해요.')?.error, 'objet_iga');

    // Every example sentence of the app, all correct.
    final dict = sqlite3.open('assets/dict.db', mode: OpenMode.readOnly);
    addTearDown(dict.close);
    final flagged = [
      for (final r in dict.select('SELECT DISTINCT e.lang, s.hanzi FROM sentences s JOIN examples e ON e.sid = s.id'))
        if (courseById(r['lang']).local.findError(r['hanzi']) != null) r['hanzi'],
    ];
    expect(flagged, ['如果沒魚了您會說什麼？']);
  });
}
