import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lllearner/exercise.dart';
import 'package:lllearner/main.dart';
import 'package:lllearner/review.dart';
import 'package:lllearner/store.dart';
import 'package:lllearner/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late Directory dir;
  setUpAll(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    dir = Directory.systemTemp.createTempSync('lllearner');
    await store.load(dir: dir.path);
    store.nextLesson!.words.forEach(store.learn);
  });
  tearDownAll(() {
    store.close();
    dir.deleteSync(recursive: true);
  });

  void phone(WidgetTester tester) {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  Widget app(Widget home, {double textScale = 1}) => MaterialApp(
    theme: buildTheme(ColorScheme.fromSeed(seedColor: seeds.first.color)),
    navigatorKey: navigator,
    scaffoldMessengerKey: messenger,
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(textScale)),
      child: child!,
    ),
    home: home,
  );

  test('the import message, in the singular and the plural', () {
    expect(importDeck('[nǐ hǎo]').ok, isFalse);
    expect(importDeck('[{"roman":"incomplet"}]').ok, isFalse);
    expect(importDeck('[{"hanzi":"雞排飯","fr":"Riz au poulet"}]').message, '1 mot ajouté au début du parcours');
    expect(
      importDeck('[{"hanzi":"珍奶","fr":"Thé"},{"hanzi":"雞排","fr":"Poulet"},{"hanzi":"雞排飯","fr":"x"},{"erreur":"a"}]')
          .message,
      '2 mots ajoutés au début du parcours, 1 déjà connu · 1 erreur à travailler notée',
    );
  });

  testWidgets('a shared reply never closes the page above, and says what came of it', (tester) async {
    await tester.pumpWidget(app(const Shell()));
    navigator.currentState!.push(MaterialPageRoute(builder: (_) => const Scaffold(body: Text('leçon en cours'))));
    await tester.pumpAndSettle();
    Future<void> share(String text) async {
      await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
        'lllearner/claude',
        const StandardMethodCodec().encodeMethodCall(MethodCall('sharedText', text)),
        (_) {},
      );
      await tester.pumpAndSettle();
      expect(find.text('leçon en cours'), findsOneWidget);
    }

    await share('Bonjour [nǐ hǎo]');
    expect(find.textContaining('Import : aucun bloc'), findsOneWidget);
    messenger.currentState!.removeCurrentSnackBar();
    await share('[{"hanzi":"鹹酥雞","fr":"Poulet frit"}]');
    expect(find.text('Import : 1 mot ajouté au début du parcours'), findsOneWidget);
  });

  testWidgets('reviews fit a phone with large text', (tester) async {
    phone(tester);
    for (final scale in [1.0, 1.3, 2.0]) {
      await tester.pumpWidget(app(Scaffold(body: ReviewTab()), textScale: scale));
      await tester.pumpAndSettle();
      await tester.pumpWidget(app(ReviewSession(key: ValueKey(scale), ahead: true), textScale: scale));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Afficher la réponse'));
      await tester.pumpAndSettle();
      expect(find.text('Encore'), findsOneWidget);
    }
  });

  testWidgets('answers follow the zhuyin setting and are announced', (tester) async {
    phone(tester);
    store.set(() => store.pron = Pron.zhuyin);
    addTearDown(() => store.set(() => store.pron = Pron.pinyin));
    final w = store.byKey('man:你好')!;
    final exercise = makeExercise(w, Kind.recall, store.words.take(80).toList(), Random(1))!;
    await tester.pumpWidget(
      app(
        Scaffold(
          body: ExerciseView(exercise: exercise, onDone: (_) {}),
        ),
        textScale: 1.3,
      ),
    );
    await tester.tap(find.text('Je ne sais pas'));
    await tester.pumpAndSettle();
    expect(find.textContaining('nǐ hǎo'), findsNothing);
    expect(find.textContaining(w.zhuyin), findsNWidgets(2)); // its option, and the answer
    final answer = tester.getSemantics(find.text('La bonne réponse :'));
    expect(answer.flagsCollection.isLiveRegion, isTrue);
    expect(answer.label, allOf(contains('你好'), contains('Bonjour')));
  });
}
