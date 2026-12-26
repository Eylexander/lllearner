import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lllearner/audio.dart';
import 'package:lllearner/chat.dart';
import 'package:lllearner/coach.dart';
import 'package:lllearner/correction.dart';
import 'package:lllearner/course.dart';
import 'package:lllearner/course_local.dart';
import 'package:lllearner/fiche.dart';
import 'package:lllearner/local.dart';
import 'package:lllearner/packs.dart';
import 'package:lllearner/store.dart';
import 'package:lllearner/theme.dart';
import 'package:lllearner/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final messages = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  late Directory dir;
  late Map<String, Object> device;
  final home = Directory.systemTemp.createTempSync('lllearner');
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await store.load(dir: home.path);
  });
  tearDownAll(() {
    store.close();
    home.deleteSync(recursive: true);
  });
  setUp(() {
    dir = Directory.systemTemp.createTempSync('lllearner');
    device = {'api': 34, 'abi': 'arm64-v8a', 'ram': 7800000000, 'free': 3000000000};
    messages.setMockMethodCallHandler(android, (call) async => call.method == 'device' ? device : null);
  });
  tearDown(() => dir.deleteSync(recursive: true));

  const pack = Pack(
    id: 'test',
    version: 1,
    title: 'Modèle de test',
    description: 'Un modèle',
    url: 'http://127.0.0.1/',
    bytes: 3,
    sha256: '',
    credits: 'CC0',
    kind: PackKind.model,
  );

  /// The app started with that model on the phone.
  Future<void> installed() async {
    File('${dir.path}/packs/test-1.pack').createSync(recursive: true);
    File('${dir.path}/packs/test-1.pack.cache/weights').createSync(recursive: true);
    packs.dispose();
    packs = Packs([pack]);
    await packs.load(dir: dir.path);
  }

  Future<void> show(WidgetTester tester, Widget Function() page) => tester.pumpWidget(
    MaterialApp(
      navigatorKey: navigator,
      theme: buildTheme(ColorScheme.fromSeed(seedColor: seeds.first.color)),
      home: Scaffold(
        body: ListenableBuilder(listenable: store, builder: (context, _) => page()),
      ),
    ),
  );

  testWidgets('who answers: the model or Claude, always the learner’s choice', (tester) async {
    addTearDown(() => packs = Packs(catalog));
    await tester.binding.setSurfaceSize(const Size(800, 4000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final opened = <String>[];
    messages.setMockMethodCallHandler(claude, (call) async {
      opened.add(call.arguments as String);
      return true;
    });
    await tester.runAsync(() async {
      expect(assistant, Assistant.claudeApp);
      await store.setApiKey('sk-ant-x');
      expect(assistant, Assistant.claudeApi);
      await installed();
    });
    await show(tester, () => CoachTab()); // ignore: prefer_const_constructors
    expect(assistant, Assistant.claudeApi); // a key was there first
    await tester.tap(find.text('Hors ligne'));
    await tester.pumpAndSettle();
    expect(assistant, Assistant.local);
    expect(find.textContaining('sans Internet'), findsOneWidget);
    expect(store.backup(), contains('"preferLocal":true'));

    // Without a key, Claude is its app, and what the model can't do opens there.
    store.set(() => store.apiKey = '');
    await tester.pumpAndSettle();
    expect(assistant, Assistant.local);
    double y(String text) => tester.getTopLeft(find.text(text)).dy;
    await tester.showKeyboard(find.widgetWithText(TextField, '我想喝珍珠奶茶'));
    expect(tester.testTextInput.isVisible, isTrue);
    const forClaude = ['Leçon sur mesure', 'Expliquer mes erreurs', 'Entraînement ciblé', 'Lecture', 'Rédaction'];
    final note = tester.getTopLeft(find.textContaining('elles s’ouvrent dans Claude')).dy;
    for (final title in forClaude) {
      expect(y(title), greaterThan(note));
      await tester.tap(find.text(title));
      await tester.pump();
    }
    expect(opened, hasLength(5));
    expect(tester.testTextInput.isVisible, isFalse); // or it would come back over the page
    expect(opened.first, contains('8 nouveaux mots'));

    await tester.tap(find.text('Claude'));
    await tester.pumpAndSettle();
    expect(assistant, Assistant.claudeApp);
    expect(find.textContaining('elles s’ouvrent dans Claude'), findsNothing);
    expect(y('Leçon sur mesure'), lessThan(y('Conversation')));
    await tester.tap(find.text('Marché de nuit'));
    await tester.pump();
    expect(opened.last, contains('Jouons une conversation au marché de nuit'));

    store.set(() => store.preferLocal = null); // never chosen: the model, if there's no key
    expect(assistant, Assistant.local);
    packs.delete(pack);
    await tester.pumpAndSettle();
    expect(assistant, Assistant.claudeApp);
    expect(find.text('Hors ligne'), findsNothing);
    expect(find.text(pack.title), findsOneWidget); // suggested again
    expect(Directory('${dir.path}/packs').listSync(), isEmpty); // the engine's cache went with the model
  });

  testWidgets('a lesson’s words: explained by the model, the lesson by Claude', (tester) async {
    addTearDown(() => packs = Packs(catalog));
    await tester.binding.setSurfaceSize(const Size(800, 6000));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final lesson = store.nextLesson!;
    await show(tester, () => LessonFiche(lesson, key: const ValueKey(1)));
    expect(find.text('Expliquer ce mot'), findsNothing);
    expect(find.text('Explication complète par l’assistant'), findsOneWidget);
    await tester.runAsync(installed);
    await show(tester, () => LessonFiche(lesson, key: const ValueKey(2)));
    expect(find.text('Expliquer ce mot'), findsNWidgets(lesson.words.length));
    expect(find.text('Explication complète par Claude'), findsOneWidget);
  });

  test('phones that can’t run a model: not offered, never loaded', () async {
    expect(modelBlocked(api: 28, abi: 'arm64-v8a', ram: 5600000000), isNull);
    expect(modelBlocked(api: 27, abi: 'arm64-v8a', ram: 7800000000), contains('Android 9'));
    expect(modelBlocked(api: 34, abi: 'armeabi-v7a', ram: 7800000000), contains('processeur'));
    expect(modelBlocked(api: 34, abi: 'arm64-v8a', ram: 3900000000), contains('6 Go'));
    device['api'] = 27;
    await installed();
    addTearDown(() => packs = Packs(catalog));
    expect(packs.model, isNull);
    expect(packs.blocked(pack), contains('Android 9'));
  });

  test('the model’s errors, before it is loaded', () async {
    await expectLater(LocalModel('${dir.path}/none').ask('', []), emitsError(contains('introuvable')));
    final file = File('${dir.path}/model')..createSync();
    device['free'] = 900000000;
    await expectLater(LocalModel(file.path).ask('', []), emitsError(contains('Mémoire insuffisante')));
  });

  test('the local prompt: short, with what to practise from the reviews', () async {
    expect(localSystem(), allOf(contains('Il débute'), contains(store.nextLesson!.words.first.hanzi)));

    final words = store.words.take(40).toList()..forEach(store.learn);
    store.grade(words[7], Grade.again);
    expect(store.practice().first, words[7]);
    store.setAbout('x' * 5000);
    store.addPatterns([for (var i = 0; i < 12; i++) 'erreur $i']);
    for (final c in courses) {
      store.setCourse(c);
      expect(localSystem(), allOf(contains(c.claude), contains(c.local.writing), isNot(contains('{'))));
      expect(localSystem().length, lessThan(2500));
    }

    store.setCourse(courseById('man'));
  });

  test('scenes: one for each scenario, romanized from the deck only', () {
    addTearDown(() => store.setCourse(courseById('man')));
    for (final c in courses) {
      store.setCourse(c);
      expect(c.local.scenes.keys, unorderedEquals(c.scenarios.keys));
      expect(c.local.talk, allOf(contains('{personnage}'), contains('{lieu}')));
      expect(c.local.scene, allOf(contains('{personnage}'), contains('{lieu}'), contains('deux lignes')));
      for (final s in c.local.scenes.values) {
        expect([s.opening.hanzi, s.opening.roman, s.opening.fr, s.place, s.role], everyElement(isNotEmpty));
      }
    }
    expect(store.course.id, 'kor');
    expect(sceneLine('네, 카드로 계산해 주세요.\nJe peux payer par carte.').fr, isEmpty); // its French can't be trusted
    expect(sceneLine('네, 카드로 계산해 주세요.\nJe peux payer par carte.').hanzi, '네, 카드로 계산해 주세요.');
    expect(sceneLine('네, 아메리카노요.\n샷 추가할까요?').hanzi, '네, 아메리카노요. 샷 추가할까요?'); // written in two
    store.setCourse(courseById('man'));
    const reply = '1. 我喜歡台灣。\n\n2. J’aime Taïwan.';
    expect(sceneLine(reply), (hanzi: '我喜歡台灣。', roman: 'wǒ xǐhuān Táiwān.', fr: 'J’aime Taïwan.'));
    expect(sceneLine(reply, done: false).fr, isEmpty); // still being written
    expect(sceneLine('我喜歡魑魅。\nJ’aime les démons.').roman, isEmpty); // a word the deck lacks
    expect(sceneLine('好啊！\nD’accord !').roman, 'hǎo a!'); // a particle the deck reads otherwise
    expect(sceneLine('喔，不錯耶！').roman, 'o, bùcuò ye!');
    expect(sceneLine('慢慢地走。').roman, isEmpty);
    expect(sceneLine('你好！\nWhat do you like to eat?').fr, isEmpty);
    expect(sceneLine('你好！\nNǐ hǎo!').fr, isEmpty);
    expect(sceneLine(''), (hanzi: '', roman: '', fr: ''));
  });

  test('a long role-play: the scene stays, the oldest exchanges go', () {
    List<Map<String, String>> talk(int n) => [
      for (var i = 0; i < n; i++) {'role': i.isEven ? 'user' : 'assistant', 'content': '$i'.padRight(100)},
    ];
    expect(recent(talk(11)), hasLength(11));
    final kept = recent(talk(41)).map((m) => int.parse(m['content']!.trim())).toList();
    expect(kept.take(2), [0, 1]);
    expect(kept.last, 40);
    expect(kept.skip(2), [for (var i = 41 - kept.length + 2; i < 41; i++) i]);
    expect(kept[2].isEven, isTrue); // still one speaker after the other
    expect(kept, hasLength(17));
    expect(recent(talk(3), chars: 1), hasLength(3));
  });

  testWidgets('a role-play: opens without the model, and shows its lines like examples', (tester) async {
    final scene = store.course.local.scenes['Marché de nuit']!;
    var asked = <Map<String, String>>[];
    await show(
      tester,
      () => ChatPage(
        '(La scène commence.)',
        ask: (messages) {
          asked = [...messages];
          return Stream.value('我喜歡台灣。\nJ’aime Taïwan.');
        },
        local: true,
        opening: scene.opening,
      ),
    );
    expect(asked, isEmpty);
    expect(find.text(scene.opening.fr), findsOneWidget);
    await tester.enterText(find.byType(TextField), '你好');
    await tester.tap(find.byTooltip('Envoyer'));
    await tester.pumpAndSettle();
    expect(asked.map((m) => m['content']), [
      '(La scène commence.)',
      '${scene.opening.hanzi}\n${scene.opening.fr}',
      '你好',
    ]);
    expect(find.text('J’aime Taïwan.'), findsOneWidget);
    expect(find.textContaining('peut se tromper'), findsOneWidget); // once, not under each line
    expect(find.text('wǒ xǐhuān Táiwān.'), findsOneWidget);
  });

  test('a recording: a louder WAV with silence around, or nothing if nobody spoke', () {
    Uint8List pcm(int samples, int level) =>
        Int16List.fromList([for (var i = 0; i < samples; i++) i.isEven ? level : -level]).buffer.asUint8List();
    final file = wav(pcm(16000, 1000))!;
    final data = ByteData.sublistView(file);
    expect(String.fromCharCodes(file.take(4)), 'RIFF');
    expect(data.getUint32(4, Endian.little), file.length - 8);
    expect(data.getUint32(24, Endian.little), 16000);
    expect(data.getUint32(40, Endian.little), 64000); // two seconds: one said, half a second on each side
    expect(file, hasLength(44 + 64000));
    expect(
      [
        for (final i in [0, 7999, 8000, 8001, 24000]) data.getInt16(44 + 2 * i, Endian.little),
      ],
      [0, 0, 29000, -29000, 0],
    );
    expect(wav(pcm(16000, -32768)), isNotNull); // no overflow
    expect(wav(pcm(16000, 40)), isNull);
    expect(wav(pcm(1000, 5000)), isNull); // a double tap
    expect(wav(Uint8List(0)), isNull);
  });

  group('speaking in a role-play', () {
    late List<String> calls, said;
    late List<List<Map<String, String>>> asked;
    PlatformException? refused;
    Uint8List? recorded;
    late StreamController<String> heard;
    setUp(() {
      calls = [];
      said = [];
      asked = [];
      refused = null;
      heard = StreamController();
      messages.setMockMethodCallHandler(android, (call) async {
        calls.add(call.method);
        if (call.method == 'record' && refused != null) throw refused!;
        return call.method == 'stopRecording' ? Uint8List.fromList([1, 2]) : null;
      });
      messages.setMockMethodCallHandler(const MethodChannel('flutter_tts'), (call) async {
        if (call.method == 'speak') said.add(call.arguments is Map ? '${call.arguments['text']}' : '${call.arguments}');
        return 1;
      });
      addTearDown(() => messages.setMockMethodCallHandler(const MethodChannel('flutter_tts'), null));
    });
    Future<void> open(WidgetTester tester) => show(
      tester,
      () => ChatPage(
        '(La scène commence.)',
        ask: (messages) {
          asked.add([...messages]);
          return Stream.value('我喜歡台灣。\nJ’aime Taïwan.');
        },
        hear: (pcm) {
          recorded = pcm;
          return heard.stream;
        },
        local: true,
        opening: store.course.local.scenes['Marché de nuit']!.opening,
      ),
    );
    String field(WidgetTester tester) => tester.widget<TextField>(find.byType(TextField)).controller!.text;
    Future<void> tap(WidgetTester tester, String tooltip) async {
      await tester.tap(find.byTooltip(tooltip));
      await tester.pump();
      await tester.pump();
    }

    testWidgets('is checked before it is sent, then the reply is read aloud', (tester) async {
      await open(tester);
      await tap(tester, 'Parler');
      expect(calls, containsAllInOrder(['stopClip', 'record'])); // no voice in the recording
      await tap(tester, 'Terminer');
      expect(recorded, [1, 2]);
      heard.add(' 我要\n這個。');
      heard.close();
      await tester.pumpAndSettle();
      expect(field(tester), '我要 這個。');
      expect(find.textContaining('Vérifiez votre phrase'), findsOneWidget);
      expect(asked, isEmpty);
      await tap(tester, 'Envoyer');
      await tester.pumpAndSettle();
      expect(asked.single.last['content'], '我要 這個。');
      expect(said, ['我喜歡台灣。']); // without its French

      await tester.enterText(find.byType(TextField), '你好');
      await tap(tester, 'Envoyer');
      await tester.pumpAndSettle();
      expect(asked, hasLength(2));
      expect(said, hasLength(1)); // written: silent
    });

    testWidgets('can be refused, stopped, and never goes on behind another app', (tester) async {
      await open(tester);
      refused = PlatformException(code: 'denied');
      await tap(tester, 'Parler');
      expect(find.textContaining('autorisez le micro'), findsOneWidget);
      refused = null;

      await tester.enterText(find.byType(TextField), '你好');
      await tap(tester, 'Parler');
      await tap(tester, 'Terminer');
      await tap(tester, 'Arrêter');
      expect(field(tester), '你好'); // nothing was lost
      expect(heard.hasListener, isFalse);

      heard = StreamController();
      await tap(tester, 'Parler');
      for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden]) {
        tester.binding.handleAppLifecycleStateChanged(s);
      }
      await tester.pump();
      expect(calls.last, 'stopRecording');
      for (final s in [AppLifecycleState.inactive, AppLifecycleState.resumed]) {
        tester.binding.handleAppLifecycleStateChanged(s);
      }
      heard.addError('Rien entendu');
      await tester.pumpAndSettle();
      expect(find.text('Rien entendu'), findsOneWidget);

      heard = StreamController();
      await tap(tester, 'Parler'); // at once: the message doesn't cover it
      expect(calls.last, 'record');
      await tester.pump(maxRecording);
      expect(calls.last, 'stopRecording');
      expect(find.byTooltip('Terminer'), findsNothing); // it stops by itself

      await tester.pumpWidget(const SizedBox());
      expect(heard.hasListener, isFalse);
    });
  });

  testWidgets('a word’s explanation: under its card, with nothing more to ask', (tester) async {
    final w = store.words.first;
    await show(
      tester,
      () => ChatPage('', ask: (_) => Stream.value('On l’emploie souvent.'), local: true, header: WordCard(w)),
    );
    await tester.pumpAndSettle();
    expect(find.text(w.fr), findsOneWidget);
    expect(find.text('On l’emploie souvent.'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
  });

  testWidgets('a correction: known errors only, and never « correct »', (tester) async {
    var version = '';
    Object? failure;
    var asked = 0;
    List<String> shown() => [for (final t in tester.widgetList<ExampleTile>(find.byType(ExampleTile))) t.example.hanzi];
    Future<void> check(String sentence) async {
      if (find.byType(CorrectionPage).evaluate().isEmpty) {
        await show(
          tester,
          () => CorrectionPage(
            sentence,
            fix: (_) async {
              asked++;
              if (failure case final f?) throw f;
              return version;
            },
          ),
        );
      } else {
        await tester.enterText(find.byType(TextField), sentence);
        await tester.tap(find.text('Vérifier'));
      }
      await tester.pumpAndSettle();
    }

    version = '我沒有時間。';
    await check('我不有時間。'); // a rule, and the model agrees
    expect(find.text('Correction proposée'), findsOneWidget);
    expect(shown(), [version]);
    expect(find.text(explanations['buyou']!), findsOneWidget);

    version = '我不有時間。';
    await check('我不有時間。'); // the rule alone: no corrected sentence
    expect(find.text('À vérifier'), findsOneWidget);
    expect(find.text(explanations['buyou']!), findsOneWidget);
    expect(shown(), isEmpty);

    version = '我非常喜歡茶。';
    await check('我很喜歡茶。'); // the model rewrote a right sentence
    expect(find.textContaining('Aucune erreur repérée'), findsOneWidget);
    expect(find.textContaining('ne garantit pas'), findsOneWidget);
    expect(shown(), isEmpty);

    asked = 0;
    await check('wǒ bù yǒu shíjiān');
    expect(find.textContaining('ne relit pas le pinyin'), findsOneWidget);
    expect(asked, 0);

    failure = 'Mémoire insuffisante';
    await check('我不有時間。'); // the rule doesn't need the model
    expect(find.text('Mémoire insuffisante'), findsOneWidget);
    expect(find.text('À vérifier'), findsOneWidget);
    await check('我很喜歡茶。');
    expect(find.text('Mémoire insuffisante'), findsOneWidget);
    expect(find.textContaining('Aucune erreur'), findsNothing);
  });

  testWidgets('the assistant’s pages fit a small phone with large text', (tester) async {
    addTearDown(() => packs = Packs(catalog));
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    Future<void> through() async {
      await tester.pumpAndSettle();
      for (var i = 0; i < 25; i++) {
        await tester.drag(find.byType(ListView).first, const Offset(0, -400));
        await tester.pumpAndSettle(); // an overflow fails the test
      }
    }

    await show(tester, () => CoachTab(key: const ValueKey(1)));
    await through();
    await tester.scrollUntilVisible(find.text('Importer des mots'), 300, scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Importer des mots'));
    await through();
    await tester.runAsync(installed);
    await show(tester, () => CoachTab(key: const ValueKey(2)));
    await through();
    final opening = store.course.local.scenes['Restaurant']!.opening;
    await show(
      tester,
      () => ChatPage('', title: 'Restaurant', ask: (_) => Stream.value('好。'), local: true, opening: opening),
    );
    await through();
    await show(tester, () => CorrectionPage('我不有時間。', fix: (_) async => '我沒有時間。'));
    await through();
  });

  testWidgets('the chat: loading, streaming, stopping, retrying, never importing', (tester) async {
    late StreamController<String> engine;
    var asked = <Map<String, String>>[];
    var stopped = 0, closed = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(ColorScheme.fromSeed(seedColor: seeds.first.color)),
        home: const Scaffold(),
      ),
    );
    tester
        .state<NavigatorState>(find.byType(Navigator))
        .push(
          MaterialPageRoute(
            builder: (_) => ChatPage(
              'Commence !',
              ask: (messages) {
                asked = [...messages];
                engine = StreamController(onCancel: () => stopped++);
                return engine.stream;
              },
              close: () => closed = true,
              local: true,
            ),
          ),
        );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    Future<void> piece(String s) async {
      engine.add(s);
      await tester.pump();
      await tester.pump();
    }

    expect(find.textContaining('Chargement'), findsOneWidget);
    await piece('');
    expect(find.textContaining('réfléchit'), findsOneWidget);
    await piece('你');
    await piece('好');
    expect(find.text('你好'), findsOneWidget);
    expect(find.textContaining('peut se tromper'), findsOneWidget);

    await tester.tap(find.byTooltip('Arrêter')); // what was written stays
    await tester.pump();
    expect((stopped, find.text('你好').evaluate().length), (1, 1));
    await tester.enterText(find.byType(TextField), '謝謝');
    await tester.tap(find.byTooltip('Envoyer'));
    await tester.pump();
    expect(asked.map((m) => m['content']), ['Commence !', '你好', '謝謝']);
    await tester.tap(find.byTooltip('Arrêter')); // before anything was written
    await tester.pump();
    expect(find.text('Réponse arrêtée'), findsOneWidget);

    await tester.tap(find.text('Réessayer'));
    await tester.pump();
    expect(asked, hasLength(3));
    await piece('Un début');
    engine.addError('Mémoire insuffisante');
    await tester.pump();
    await tester.pump();
    expect(find.text('Mémoire insuffisante'), findsOneWidget);
    expect(find.text('Un début'), findsNothing);

    Future<void> whole(String s) async {
      await tester.tap(find.text('Réessayer').evaluate().isEmpty ? find.byTooltip('Envoyer') : find.text('Réessayer'));
      await tester.pump();
      await piece(s);
      await engine.close();
      await tester.pump();
      await tester.pump();
    }

    await whole('Voici [{"hanzi": "雞排", "fr": coupé');
    expect(find.byType(SnackBar), findsNothing);
    expect(find.byIcon(Icons.error_outline), findsNothing);
    await tester.enterText(find.byType(TextField), 'Encore');
    await whole('[{"hanzi": "雞排飯", "roman": "jīpái fàn", "fr": "Riz au poulet"}]');
    await tester.enterText(find.byType(TextField), 'Et mes erreurs ?');
    await whole('[{"erreur": "confond 二 et 兩"}]');
    expect(find.byType(SnackBar), findsNothing);
    expect(store.byKey('man:雞排飯'), isNull);
    expect(store.patterns, isNot(contains('confond 二 et 兩')));

    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pumpAndSettle();
    expect(closed, isTrue);
  });

  testWidgets('Claude’s replies: their words and errors are imported', (tester) async {
    await show(
      tester,
      () => ChatPage(
        'Commence !',
        ask: (_) => Stream.value(
          '[{"hanzi": "雞排飯", "roman": "jīpái fàn", "fr": "Riz au poulet"}, {"erreur": "confond 二 et 兩"}]',
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(SnackBar), findsOneWidget);
    expect(store.byKey('man:雞排飯'), isNotNull);
    expect(store.patterns, contains('confond 二 et 兩'));
  });
}
