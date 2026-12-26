import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:lllearner/course.dart';
import 'package:lllearner/exercise.dart';
import 'package:lllearner/pinyin.dart';
import 'package:lllearner/store.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late String dir;
  final opened = <Store>[];
  setUp(() {
    dir = Directory.systemTemp.createTempSync('lllearner').path;
    SharedPreferences.setMockInitialValues({});
  });
  tearDown(() {
    for (final s in opened) {
      s.close();
    }
    opened.clear();
    Directory(dir).deleteSync(recursive: true);
  });

  /// A user.db from an older version, with this state JSON.
  void oldDb(Map<String, Object?> state) => sqlite3.open('$dir/user.db')
    ..execute('CREATE TABLE meta(k TEXT PRIMARY KEY, v TEXT)')
    ..execute("INSERT INTO meta VALUES ('state', ?)", [jsonEncode(state)])
    ..close();

  Future<Store> fresh() async {
    final s = Store();
    await s.load(dir: dir);
    opened.add(s);
    return s;
  }

  test('a fresh install starts with onboarding and the first lesson', () async {
    final s = await fresh();
    expect(s.onboarded, isFalse);
    expect(s.course.id, 'man');
    expect(s.words.length, greaterThan(6000));
    expect(s.units.first.section, 'Les essentiels');
    expect(s.units.first.title, 'Salutations');
    final first = s.nextLesson!;
    expect(first.words.first.hanzi, '你好');
    for (final l in s.units.expand((u) => u.lessons)) {
      expect(l.words.length, inInclusiveRange(3, Store.lessonSize + 2));
    }
    // Long levels are cut into units of at most 8 lessons.
    expect(s.units.firstWhere((u) => u.section == 'Niveau 1 · Débutant').name, 'Débutant · 1/7');
    expect(s.units.every((u) => u.lessons.length <= Store.lessonsPerUnit), isTrue);

    for (final w in first.words) {
      s.learn(w);
    }
    expect(first.done, isTrue);
    expect(s.nextLesson, isNot(first));
    expect(s.learned.length, first.words.length);
    expect(s.learnedToday, first.words.length);
    expect(s.due, isEmpty); // first review tomorrow
    expect(s.forecast()[1], first.words.length);
    expect(s.streak, 1);
  });

  test('state from before courses: Hokkien dropped, Mandarin progress kept', () async {
    sqlite3.open('$dir/user.db')
      ..execute('CREATE TABLE meta(k TEXT PRIMARY KEY, v TEXT)')
      ..execute(
        'CREATE TABLE progress(key TEXT PRIMARY KEY, ease REAL, interval REAL, reps INTEGER, lapses INTEGER, due INTEGER)',
      )
      ..execute("INSERT INTO meta VALUES ('state', ?)", [
        jsonEncode({
          'active': ['hok', 'man'],
          'mistakes': ['man:謝謝'],
          'streak': 3,
          'lastDay': '2026-01-01',
          'newToday': 2,
          'newPerDay': 20,
        }),
      ])
      ..execute("INSERT INTO progress VALUES ('man:謝謝', 2.5, 3, 2, 0, 0)")
      ..execute("INSERT INTO progress VALUES ('hok:多謝', 2.5, 3, 2, 0, 0)")
      ..close();
    final s = await fresh();
    expect(s.onboarded, isTrue);
    expect(s.course.id, 'man');
    expect(s.dailyGoal, 20);
    expect(s.byKey('man:謝謝')!.reps, 2);
    expect(s.byKey('hok:多謝'), isNull);
    expect(s.mistakes, ['man:謝謝']);
    expect(s.due.map((w) => w.key), ['man:謝謝']);
  });

  test('migrates the SharedPreferences store into SQLite, once', () async {
    SharedPreferences.setMockInitialValues({
      'db': jsonEncode({
        'active': ['man'],
        'progress': {
          'man:謝謝': [2.5, 3, 2, 0, 0],
        },
        'imported': [
          {'lang': 'man', 'hanzi': '鹹酥雞', 'roman': 'xiánsūjī', 'fr': 'Poulet frit', 'tag': 'Claude'},
          {'lang': 'man', 'hanzi': '謝謝', 'roman': 'xièxie', 'fr': 'Merci', 'tag': 'Claude'}, // bundled: dropped
        ],
        'newPerDay': 20,
      }),
    });
    final s = await fresh();
    expect(s.onboarded, isTrue);
    expect(s.words.first.key, 'man:鹹酥雞');
    expect(s.byKey('man:謝謝')!.reps, 2);
    expect(s.dailyGoal, 20);
    expect((await SharedPreferences.getInstance()).getKeys(), isEmpty);

    final again = await fresh();
    expect(again.byKey('man:謝謝')!.reps, 2);
    expect(again.byKey('man:鹹酥雞')!.imported, isTrue);
  });

  test('imports become the next lessons; settings persist', () async {
    final s = await fresh();
    expect(s.addWords([Word('man', '鹹酥雞', 'xiánsūjī', 'Poulet frit', 'Marché de nuit')]), 1);
    expect(s.addWords([Word('man', '謝謝', 'xièxie', 'Merci', 'Claude')]), 0); // already bundled
    expect(s.units.first.section, 'Vos mots de l’assistant');
    expect(s.units.first.title, 'Marché de nuit');
    expect(s.nextLesson!.words.single.hanzi, '鹹酥雞');
    s.set(() {
      s.onboarded = true;
      s.pron = Pron.both;
      s.dynamicColor = false;
      s.seed = 2;
      s.voice = {'name': 'cmn-tw-x-ctd-local', 'locale': 'zh-TW'};
      s.reminder = true;
      s.reminderAt = 8 * 60 + 30;
    });
    s.grade(s.byKey('man:你好')!, Grade.good);

    final again = await fresh();
    expect(again.words.first.key, 'man:鹹酥雞');
    expect(again.byKey('man:你好')!.reps, 1);
    expect((again.onboarded, again.pron, again.dynamicColor, again.seed), (true, Pron.both, false, 2));
    expect((again.voice?['name'], again.reminder, again.reminderAt), ('cmn-tw-x-ctd-local', true, 510));
  });

  test('one voice per course; the old single one goes to the course it speaks', () async {
    oldDb({
      'course': 'kor',
      'voice': {'name': 'cmn-tw-x-ctd-local', 'locale': 'cmn_TW'},
    });
    final s = await fresh();
    expect(s.voice, isNull); // Korean never had one
    s.setCourse(courseById('man'));
    expect(s.voice?['name'], 'cmn-tw-x-ctd-local');
    s.setCourse(courseById('kor'));
    s.set(() => s.voice = {'name': 'ko-kr-x-ism-local', 'locale': 'ko-KR'});

    final again = await fresh();
    expect(again.voice?['name'], 'ko-kr-x-ism-local');
    again.setCourse(courseById('man'));
    expect(again.voice?['name'], 'cmn-tw-x-ctd-local');
    again.set(() => again.voice = null);
    expect((await fresh()).voice, isNull);
  });

  group('the API key moves out of user.db', () {
    const key = 'sk-ant-api03-SECRET';
    bool leaked() => ['user.db', 'user.db-wal'].map((f) => File('$dir/$f')).any((f) {
      return f.existsSync() && latin1.decode(f.readAsBytesSync()).contains(key);
    });

    test('into its own file, leaving no trace', () async {
      oldDb({'apiKey': key, 'about': 'Taipei'});
      expect(leaked(), isTrue);
      final s = await fresh();
      expect((s.apiKey, s.about), (key, 'Taipei'));
      expect(leaked(), isFalse);
      s.setAbout('Tainan');
      expect(leaked(), isFalse);
      expect((await fresh()).apiKey, key);

      await s.setApiKey('');
      expect((await fresh()).apiKey, '');
    });

    test('after a failure, at the next launch', () async {
      oldDb({'apiKey': key});
      final blocker = Directory('$dir/claude_api_key.tmp')..createSync(); // the file can't be written
      final s = await fresh();
      expect(s.apiKey, key);
      s.setAbout('Tainan'); // must not drop the only copy
      s.close();
      opened.remove(s);
      blocker.deleteSync();

      final again = await fresh();
      expect((again.apiKey, again.about), (key, 'Tainan'));
      expect(leaked(), isFalse);
    });

    test('when the app was killed after writing the file', () async {
      oldDb({'apiKey': key});
      File('$dir/claude_api_key').writeAsStringSync(key);
      expect((await fresh()).apiKey, key);
      expect(leaked(), isFalse);
    });
  });

  group('a backup', () {
    const key = 'sk-ant-api03-SECRET';

    /// A learner of both courses.
    Future<Store> learner() async {
      final s = await fresh();
      s.addWords([
        Word('man', '鹹酥雞', 'xiánsūjī', 'Poulet frit', 'Marché de nuit'),
        Word('kor', '떡볶이집', 'tteokbokkijip', 'Bar à tteokbokki', 'Séoul'),
      ]);
      s.grade(s.byKey('man:你好')!, Grade.again);
      s.learn(s.byKey('man:鹹酥雞')!);
      s.setCourse(courseById('kor'));
      s.learn(s.byKey('kor:가다')!);
      s.addPatterns(['은/는']);
      s.set(() {
        s.onboarded = true;
        s.voice = {'name': 'ko-kr-x-ism-local', 'locale': 'ko-KR'};
        s.reminder = true;
        s.speechRate = 0.25;
      });
      return s;
    }

    /// Everything a backup covers, without its date.
    Map<String, Object?> content(Store s) => (jsonDecode(s.backup()) as Map).cast<String, Object?>()..remove('date');

    test('restores both courses on another phone, whose API key stays', () async {
      final old = await learner();
      await old.setApiKey(key);
      final text = old.backup(), before = content(old);
      expect(text, isNot(contains('sk-ant')));

      dir = Directory('$dir/other').path;
      Directory(dir).createSync();
      final s = await fresh();
      await s.setApiKey('sk-ant-api03-OTHER');
      s.learn(s.byKey('man:謝謝')!);
      s.restore(Store.parseBackup(utf8.encode(text)));
      void check(Store s) {
        expect(content(s), before);
        expect((s.course.id, s.streak, s.speechRate, s.apiKey), ('kor', 1, 0.25, 'sk-ant-api03-OTHER'));
        expect((s.byKey('kor:가다')!.reps, s.words.first.hanzi, s.patterns.single), (1, '떡볶이집', '은/는'));
        s.setCourse(courseById('man'));
        expect((s.byKey('man:你好')!.lapses, s.byKey('man:謝謝')!.isNew), (1, true));
        expect((s.words.first.hanzi, s.words.first.reps, s.mistakes.single), ('鹹酥雞', 1, 'man:你好'));
        s.setCourse(courseById('kor'));
      }

      check(s);
      check(await fresh());
      dir = Directory(dir).parent.path;
    });

    test('never holds the API key, even when it could not leave the state yet', () async {
      oldDb({'apiKey': key});
      Directory('$dir/claude_api_key.tmp').createSync(); // the file can't be written
      final s = await fresh();
      expect(s.backup(), isNot(contains('sk-ant')));
      final j = jsonDecode(s.backup()) as Map;
      (j['state'] as Map)['apiKey'] = 'sk-ant-api03-FILE';
      s.restore(Store.parseBackup(utf8.encode(jsonEncode(j))));
      expect((s.apiKey, (await fresh()).apiKey), (key, key)); // still the only copy, and not the file's
    });

    test('foreign, truncated, altered or newer: refused with a message', () async {
      final s = await learner();
      final text = s.backup();
      String altered(void Function(Map j) change) {
        final j = jsonDecode(text) as Map;
        change(j);
        return jsonEncode(j);
      }

      final bad = [
        '',
        '[]',
        '{"app":"other"}',
        text.substring(0, text.length - 1),
        altered((j) => j.remove('progress')),
        altered((j) => j.remove('state')),
        altered((j) => j['date'] = 'hier'),
        altered((j) => j['progress'][0].removeLast()),
        altered((j) => j['progress'][0][1] = 'x'),
        altered((j) => j['progress'][0][3] = 1.5),
        altered((j) => j['progress'][0][5] = 9000000000000000),
        altered((j) => j['imported'][0][4] = null),
        altered((j) => j['state']['mistakes'] = [1]),
        altered((j) => j['state']['seed'] = 99),
        altered((j) => j['state']['speechRate'] = 7),
        altered((j) => j['state']['newPerDay'] = 0),
        altered((j) => j['state']['preferLocal'] = 'x'),
        altered(
          (j) => j['state']['voices'] = {
            'man': {'name': 'x'},
          },
        ),
      ];
      for (final t in bad) {
        expect(() => Store.parseBackup(utf8.encode(t)), throwsA(contains('n’est pas une sauvegarde')), reason: t);
      }
      expect(() => Store.parseBackup([0xff, 0xfe, 0]), throwsA(contains('n’est pas une sauvegarde')));
      expect(() => Store.parseBackup(utf8.encode(altered((j) => j['version'] = 2))), throwsA(contains('plus récente')));
      Store.parseBackup(utf8.encode(altered((_) {}))); // the unaltered one passes
      final old = altered((j) => j['state'].remove('preferLocal')); // from before the local assistant
      expect(Store.parseBackup(utf8.encode(old)).state['preferLocal'], isNull);
    });

    test('a failure while writing leaves everything as it was', () async {
      final s = await learner();
      final before = content(s);
      final b = Store.parseBackup(utf8.encode(s.backup()));
      final broken = (
        date: b.date,
        progress: b.progress,
        imported: [
          <Object?>['man'],
        ],
        state: b.state,
      );
      expect(() => s.restore(broken), throwsA(anything));
      expect(content(s), before);
      expect(content(await fresh()), before);
      s.learn(s.byKey('kor:안녕하세요')!); // no transaction left open
      expect(s.counts, (learned: 4, imported: 2));
    });
  });

  test('an interrupted dictionary copy is never taken for a valid one', () async {
    final copy = File('$dir/dict.db')..writeAsBytesSync(List.filled(100, 7)); // another version's
    final blocker = Directory('$dir/dict.db.tmp')..createSync();
    await expectLater(Store().load(dir: dir), throwsA(isA<FileSystemException>()));
    expect(copy.readAsBytesSync(), List.filled(100, 7)); // nothing half-written in its place
    blocker.deleteSync();
    expect((await fresh()).words, isNotEmpty);
    expect(copy.lengthSync(), File('assets/dict.db').lengthSync());
  });

  test('example sentences, chosen for the word or found by search', () async {
    final s = await fresh();
    expect(s.examples(s.byKey('man:你好')!).map((e) => e.hanzi), everyElement(isNot(contains('你好像'))));
    final thanks = s.examples(s.byKey('man:謝謝')!);
    expect(thanks, isNotEmpty);
    expect(thanks.every((e) => e.hanzi.contains('謝謝') && e.roman.isNotEmpty && e.fr.isNotEmpty), isTrue);
    s.addWords([Word('man', '咖啡廳', 'kāfēitīng', 'Café (lieu)', 'Claude')]);
    for (final e in s.examples(s.byKey('man:咖啡廳')!)) {
      expect(e.hanzi, contains('咖啡廳'));
    }
  });

  test('wrong answers follow the same rules as computed the slow way', () async {
    final s = await fresh();
    String core(String fr) => plain(fr.split(';').first.replaceAll(RegExp(r'\(.*?\)'), '').trim());
    final pool = s.words.take(300).toList();
    for (final (i, w) in pool.indexed) {
      final others =
          pool
              .where(
                (o) =>
                    o.hanzi != w.hanzi &&
                    plain(o.roman) != plain(w.roman) &&
                    core(o.fr) != core(w.fr) &&
                    !o.fr.contains(w.fr) &&
                    !w.fr.contains(o.fr),
              )
              .toList()
            ..shuffle(Random(i));
      int rank(Word o) =>
          (o.hanzi.length == w.hanzi.length ? 0 : 3) +
          (o.tag == w.tag ? 0 : 1) -
          (o.hanzi.split('').any(w.hanzi.contains) ? 1 : 0);
      others.sort((a, b) => rank(a).compareTo(rank(b)));
      final expected = <Word>[];
      for (final o in others) {
        if (expected.length < 3 && !expected.any((p) => core(p.fr) == core(o.fr))) expected.add(o);
      }
      final ex = makeExercise(w, Kind.recall, pool, Random(i))!;
      expect({for (final o in ex.options) o.word}, {w, ...expected}, reason: w.hanzi);
    }
  });

  test('every word of the deck has pinyin the app can split into syllables', () async {
    final s = await fresh();
    final bad = [
      for (final w in s.words)
        if (syllables(w.roman).any((p) => p.tone == 0 && RegExp(r'\p{L}', unicode: true).hasMatch(p.text))) w.roman,
    ];
    expect(bad, isEmpty);
  });

  test('SRS intervals grow on success and reset on failure', () {
    final w = Word('man', '吃', 'chī', 'Manger', 'Verbes');
    applyGrade(w, Grade.good, DateTime(2026));
    expect(w.interval, 1);
    applyGrade(w, Grade.good, w.due!);
    expect(w.interval, 3);
    final now = w.due!;
    applyGrade(w, Grade.good, now);
    expect(w.interval, 7.5);
    expect(w.due, now.add(const Duration(hours: 180)));
    applyGrade(w, Grade.again, now);
    expect((w.interval, w.reps, w.lapses), (0, 0, 1));
    expect(w.due, now.add(const Duration(minutes: 1)));
  });

  test('a missed word is weak until mastered again', () {
    final w = Word('man', '吃', 'chī', 'Manger', 'Verbes');
    applyGrade(w, Grade.good, DateTime(2026));
    expect(w.weak, isFalse);
    applyGrade(w, Grade.again, w.due!);
    expect(w.weak, isTrue);
    while (!w.mastered) {
      expect(w.weak, isTrue);
      applyGrade(w, Grade.good, w.due!);
    }
    expect((w.weak, w.lapses), (false, 1)); // the count stays: the reminder sorts by it
    applyGrade(w, Grade.again, w.due!);
    expect(w.weak, isTrue);
  });

  test('intervals in French', () {
    expect([0.0, 0.25, 3.0, 60.0, 365.0, 511.0, 730.0, 912.5, 3650.0].map(formatInterval), [
      '1 min',
      '6 h',
      '3 j',
      '2 mois',
      '1 an',
      '1,4 an',
      '2 ans',
      '2,5 ans',
      '10 ans',
    ]);
  });

  test('SRS reviews ahead of time grow from the elapsed time', () {
    final now = DateTime(2026);
    final w = Word('man', '吃', 'chī', 'Manger', 'Verbes')
      ..reps = 3
      ..interval = 10
      ..due = now.add(const Duration(days: 8)); // last seen 2 days ago
    expect(nextInterval(w, Grade.good, now), 10); // not 25: kept, not inflated
    expect(nextInterval(w, Grade.hard, now), closeTo(2.4, 1e-9));
    w.due = now.add(const Duration(days: 1)); // 9 days elapsed
    expect(nextInterval(w, Grade.good, now), 22.5);
    w.due = now; // on time
    expect(nextInterval(w, Grade.good, now), 25);
  });

  test('parseDeck pulls the JSON array out of a Claude reply', () {
    final d = Store.parseDeck(
      'Voici tes mots :\n```json\n[{"lang":"man","hanzi":"市場","roman":"shìchǎng","fr":"marché"},'
      '{"hanzi":"捷運站","pinyin":"jiéyùn zhàn","fr":"station de métro","tag":"Ville"},'
      '{"lang":"hok","hanzi":"菜市仔","roman":"tshài-tshī-á","fr":"marché"},{"roman":"incomplet"}]\n```\nBonne révision !',
      lang: 'man',
    );
    expect(d.map((w) => w.key), ['man:市場', 'man:捷運站']); // no course for hok: skipped
    expect(d.last.roman, 'jiéyùn zhàn');
    expect(d.first.tag, 'Assistant');
    expect(() => Store.parseDeck('pas de json', lang: 'man'), throwsFormatException);
  });

  test('parsePatterns keeps the error entries of the same array', () {
    const reply = '```json\n[{"hanzi":"市場","fr":"marché"},{"erreur":"了 après le complément"},{"erreur":" "}]\n```';
    expect(Store.parsePatterns(reply), ['了 après le complément']);
    expect(Store.parseDeck(reply, lang: 'man').map((w) => w.hanzi), ['市場']);
  });

  test('words and errors are read from every JSON block, whatever other brackets surround them', () {
    const reply =
        'Bonjour [nǐ hǎo] ! [1] Voici [les "mots] :\n```json\n'
        '[{"hanzi":"市場","fr":"marché [couvert]"}]\n```\nEt [note] :\n```json\n'
        '[{"erreur":"dire \\"了]\\" trop tôt"}, {"hanzi":"捷運站","fr":"station"}]\n``` [fin]';
    expect(Store.parseDeck(reply, lang: 'man').map((w) => w.hanzi), ['市場', '捷運站']);
    expect(Store.parsePatterns(reply), ['dire "了]" trop tôt']);
    expect(() => Store.parseDeck('[nǐ hǎo] [{oups}]', lang: 'man'), throwsFormatException);
  });

  test('segment splits a sentence into the longest deck words', () async {
    final s = await fresh();
    String split(String t) => [for (final (p, w) in s.segment(t)) w == null ? '($p)' : p].join(' ');
    expect(split('我飽了。'), '我 飽 了 (。)');
    expect(split('我們喜歡喝茶'), '我們 喜歡 喝 茶');
  });

  test('characters: how they are built and their reading in a word', () async {
    final s = await fresh();
    final bao = s.character('飽')!;
    expect((bao.kind, bao.semantic, bao.phonetic), ('pictophonetic', '飠', '包'));
    expect(s.character('飠')!.readings.first.fr, contains('nourriture'));
    final hao = s.character('好')!;
    expect(hao.parts, ['女', '子']);
    expect(readingFor(hao, 'hào')!.fr, startsWith('Avoir'));
    expect(readingFor(hao, 'hao')!.roman, 'hǎo'); // letters only: the first such reading
    expect(s.character('x'), isNull);
  });

  test('every course has its deck and what the UI indexes', () async {
    final s = await fresh();
    for (final c in courses) {
      s.setCourse(c);
      expect(s.words, isNotEmpty, reason: 'no "${c.id}" deck in dict.db');
      expect(c.greetings, hasLength(3), reason: c.id); // morning, afternoon, evening
      expect(c.scenarios, isNotEmpty, reason: c.id);
    }
  });

  test('plain strips tones, accents, apostrophes and spaces for search', () {
    expect(plain("Zǎo'ān Métro"), 'zaoanmetro');
    expect(plain('nǚ xièxie'), 'nuxiexie');
    expect(plain('L’Été-là e\u0301 ㄋㄧˇ'), 'letelaeㄋㄧˇ');
  });

  test('typed words: characters, sounds without tones, other words with the same sense', () {
    Word w(String hanzi, String roman, String fr) => Word('man', hanzi, roman, fr, 'x');
    final hello = w('你好', 'nǐ hǎo', 'Bonjour ; salut'), hi = w('嗨', 'hāi', 'Salut (familier)');
    final deck = [hello, hi, w('女', 'nǚ', 'Femme'), w('再見', 'zàijiàn', 'Au revoir')];
    for (final typed in ['你好', '你好！', 'nihao', 'Ni hao', 'nǐ hǎo', 'ni3 hao3']) {
      expect(typedWord(hello, typed, deck), hello, reason: typed);
    }
    expect(typedWord(hello, 'hai', deck), hi);
    expect(typedWord(deck[2], 'nv', deck), deck[2]);
    for (final typed in ['', '3', '？', 'zaijian', 'niha']) {
      expect(typedWord(hello, typed, deck), isNull, reason: typed);
    }
  });

  test('skill levels: unknown, then cautious, then recent answers count most', () async {
    final s = await fresh();
    void answer(int n, bool ok) {
      for (var i = 0; i < n; i++) {
        s.recordAnswer(Skill.listening, ok);
      }
    }

    answer(4, true);
    expect(s.skillLevel(Skill.listening), 0);
    answer(1, true);
    expect(s.skillLevel(Skill.listening), 3);
    answer(15, true);
    expect((s.skillLevel(Skill.listening), s.skill(Skill.listening).accuracy), (5, 1));
    answer(20, false);
    expect(s.skillLevel(Skill.listening), 1);
    expect(s.answers(0), (right: 20, total: 40));
    expect(s.answers(1).total, 0);
    expect(s.weakestSkill, isNot(Skill.listening)); // the others were never practised
    // Kept by a backup, which refuses impossible figures.
    final j = jsonDecode(s.backup()) as Map;
    expect(Store.parseBackup(utf8.encode(jsonEncode(j))).state['skills'], j['state']['skills']);
    for (final v in [
      [2, 5],
      [0.5],
      [0.5, -1],
    ]) {
      j['state']['skills'] = {
        'man': {'tones': v},
      };
      expect(
        () => Store.parseBackup(utf8.encode(jsonEncode(j))),
        throwsA(contains('pas une sauvegarde')),
        reason: '$v',
      );
    }
  });

  group('exercises, which read the global store (loaded once)', () {
    final dir = Directory.systemTemp.createTempSync('lllearner');
    setUpAll(() => store.load(dir: dir.path));
    setUp(() => store.setCourse(courseById('man')));
    tearDownAll(() {
      store.close();
      dir.deleteSync(recursive: true);
    });

    test('exercises draw wrong answers from nearby or learned words only', () async {
      final s = store;
      final lesson = s.nextLesson!;
      final pool = distractorPool(lesson.words, also: lesson.words);
      expect(pool.every((w) => w.level <= 1), isTrue); // no advanced vocabulary for a beginner
      final rng = Random(3);
      for (final w in lesson.words) {
        for (final k in Kind.values) {
          if (k == Kind.write || k == Kind.build) continue; // no wrong answers
          final ex = makeExercise(w, k, pool, rng);
          if (ex == null) continue;
          expect(ex.options, hasLength(4));
          expect(ex.options.where((o) => o.correct), hasLength(1));
          expect(ex.options.map((o) => o.text).toSet(), hasLength(4));
        }
      }
      // Wrong answers look like the right one: as many characters, when the pool has enough.
      final near = s.words.take(60).toList();
      for (final w in lesson.words) {
        final ex = makeExercise(w, Kind.recall, near, rng)!;
        expect(ex.options.map((o) => o.text.length).toSet(), {w.hanzi.length}, reason: w.hanzi);
      }
      // 你好 'Bonjour' and 早安 'Bonjour (le matin)' mean the same: never options together.
      final hello = s.byKey('man:你好')!;
      for (var i = 0; i < 30; i++) {
        final ex = makeExercise(hello, Kind.meaning, pool, rng)!;
        expect(ex.options.map((o) => o.word?.hanzi), isNot(contains('早安')));
      }
    });

    test('the Korean course: its deck, polite phrases first, no tone exercise', () async {
      store.setCourse(courseById('kor'));
      expect(store.words.length, greaterThan(9000));
      final lesson = store.nextLesson!;
      expect((lesson.words.first.hanzi, lesson.words.first.roman), ('안녕하세요', 'annyeonghaseyo'));
      final pool = distractorPool(lesson.words, also: lesson.words);
      final rng = Random(1);
      for (final w in lesson.words) {
        expect(makeExercise(w, Kind.tones, pool, rng), isNull);
        expect(makeExercise(w, Kind.meaning, pool, rng)!.options, hasLength(4));
      }
      final go = store.byKey('kor:가다')!; // conjugated in its examples (갔어요)
      expect(go.level, 1);
      expect(store.examples(go), isNotEmpty);
      expect(store.examples(go).every((e) => e.roman.isNotEmpty && e.fr.isNotEmpty), isTrue);
      // Sentences split into words, not syllables: 어떻게 isn't 어 'oh'.
      String seg(String s) => store.segment(s).map((p) => '${p.$1}${p.$2 == null ? '' : '*'}').join('|');
      expect(seg('학교에 가요.'), '학교*|에| |가요*|.');
      expect(seg('물을 마셔요'), '물*|을| |마셔요*');
      expect(seg('어떻게 지내세요?'), isNot(startsWith('어*')));
      expect(seg('어떻게 지내세요?'), contains('지내*|세요'));
    });

    test('blanks are whole words, and sentences can be put back together', () async {
      final rng = Random(3);
      for (final c in courses) {
        store.setCourse(c);
        var clozes = 0, builds = 0;
        for (final w in store.words.take(400)) {
          final pool = distractorPool([w]);
          if (makeExercise(w, Kind.cloze, pool, rng) case final ex?) {
            clozes++;
            final s = ex.sentence!.hanzi;
            expect(store.segment(s).where((t) => t.$1 == w.hanzi).length, s.split(w.hanzi).length - 1, reason: s);
            expect(ex.options.where((o) => !o.correct && s.contains(o.text)), isEmpty, reason: s);
            expect(ex.options, hasLength(4));
          }
          if (makeExercise(w, Kind.build, pool, rng) case final ex?) {
            builds++;
            expect(ex.options.map((o) => o.text), containsAll(tiles(ex.sentence!.hanzi)));
            expect(ex.options.length, lessThanOrEqualTo(10));
          }
        }
        expect((c.id, clozes > 100, builds > 100), (c.id, true, true), reason: '$clozes $builds');
      }
    });
  });
}
