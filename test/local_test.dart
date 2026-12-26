import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lllearner/audio.dart';
import 'package:lllearner/chat.dart';
import 'package:lllearner/coach.dart';
import 'package:lllearner/course.dart';
import 'package:lllearner/local.dart';
import 'package:lllearner/packs.dart';
import 'package:lllearner/store.dart';
import 'package:lllearner/theme.dart';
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

  testWidgets('who answers: the only one available, or the learner’s choice', (tester) async {
    addTearDown(() => packs = Packs(catalog));
    await tester.runAsync(() async {
      expect(assistant, Assistant.claudeApp);
      await store.setApiKey('sk-ant-x');
      expect(assistant, Assistant.claudeApi);
      await installed();
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(ColorScheme.fromSeed(seedColor: seeds.first.color)),
        home: Scaffold(
          body: ListenableBuilder(
            listenable: store,
            builder: (context, _) => CoachTab(),
          ), // ignore: prefer_const_constructors
        ),
      ),
    );
    expect(assistant, Assistant.claudeApi);
    await tester.tap(find.text('Hors ligne'));
    await tester.pumpAndSettle();
    expect(assistant, Assistant.local);
    expect(find.textContaining('sans Internet'), findsOneWidget);
    expect(store.backup(), contains('"preferLocal":true'));

    store.set(() => store.apiKey = '');
    expect(assistant, Assistant.local);
    packs.delete(pack);
    await tester.pumpAndSettle();
    expect(assistant, Assistant.claudeApp);
    expect(find.text('Hors ligne'), findsNothing);
    expect(Directory('${dir.path}/packs').listSync(), isEmpty); // the engine's cache went with the model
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
    await expectLater(LocalModel('${dir.path}/none').ask([]), emitsError(contains('introuvable')));
    final file = File('${dir.path}/model')..createSync();
    device['free'] = 900000000;
    await expectLater(LocalModel(file.path).ask([]), emitsError(contains('Mémoire insuffisante')));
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
      expect(localSystem(), allOf(contains(c.claude), isNot(contains('{'))));
      expect(localSystem().length, lessThan(2500));
    }

    store.setCourse(courseById('man'));
    expect(withEntries('Bonjour !'), 'Bonjour !');
    expect(withEntries('我喜歡台灣'), startsWith('Dictionnaire :\n- 喜歡 (xǐhuān) = '));
    expect(withEntries('台灣 (Táiwān)'), '台灣 (Táiwān)'); // already given
  });

  testWidgets('the chat: loading, streaming, stopping, retrying, importing', (tester) async {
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
    expect(find.textContaining('1 mot ajouté'), findsOneWidget);

    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pumpAndSettle();
    expect(closed, isTrue);
  });
}
