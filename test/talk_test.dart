import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lllearner/audio.dart';
import 'package:lllearner/course.dart';
import 'package:lllearner/store.dart';
import 'package:lllearner/talk.dart';
import 'package:lllearner/theme.dart';
import 'package:lllearner/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  final messages = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const voice = MethodChannel('flutter_tts');
  final home = Directory.systemTemp.createTempSync('lllearner');
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await store.load(dir: home.path);
  });
  tearDownAll(() {
    store.close();
    home.deleteSync(recursive: true);
  });

  test('the end of what is said: after a real pause, whatever the room’s noise', () {
    int? end(List<int> levels) {
      final turn = Turn();
      final i = levels.indexWhere(turn.add);
      return i < 0 ? null : i;
    }

    List<int> of(int n, int level) => List.filled(n, level);
    expect(end([...of(5, 30), ...of(10, 3000), ...of(30, 30)]), 28);
    expect(end([...of(5, 30), ...of(10, 3000), ...of(10, 30), ...of(10, 3000), ...of(30, 30)]), 48); // hesitates
    expect(end([...of(5, 600), ...of(10, 3000), ...of(30, 600)]), 28); // a noisy room
    expect(end([...of(10, 3000), ...of(30, 30)]), 23); // at once
    expect(end([...of(5, 30), 9000, 9000, ...of(60, 30)]), isNull); // a click
    expect(end(of(100, 500)), isNull);
    final turn = Turn();
    of(79, 30).forEach(turn.add);
    expect(turn.silent, isFalse);
    turn.add(30);
    expect(turn.silent, isTrue);
  });

  late List<String> calls, said;
  late List<int> levels;
  late List<List<String>> asked;
  late List<StreamController<String>> hearing, replies;
  PlatformException? refused;
  bool hasVoice = true;

  setUp(() {
    store.setCourse(courseById('man'));
    (calls, said, levels, asked, hearing, replies) = ([], [], [], [], [], []);
    refused = null;
    hasVoice = true;
    messages.setMockMethodCallHandler(android, (call) async {
      calls.add(call.method == 'keepAwake' ? 'awake ${call.arguments}' : call.method);
      if (call.method == 'record' && refused != null) throw refused!;
      return switch (call.method) {
        'stopRecording' => Uint8List.fromList([1, 2]),
        'recordedLevels' => [for (final l in levels) l],
        _ => null,
      };
    });
    messages.setMockMethodCallHandler(voice, (call) async {
      if (call.method == 'speak') said.add(call.arguments is Map ? '${call.arguments['text']}' : '${call.arguments}');
      return call.method == 'speak' && !hasVoice ? 0 : 1;
    });
  });

  /// The phone's voice reached the end of the line.
  Future<void> spoken(WidgetTester tester) async {
    for (final event in ['speak.onStart', 'speak.onComplete']) {
      await messages.handlePlatformMessage(voice.name, voice.codec.encodeMethodCall(MethodCall(event, true)), (_) {});
    }
    await tester.pump();
    await tester.pump();
  }

  Future<void> wait(WidgetTester tester, int tenths) async {
    for (var i = 0; i < tenths; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  /// The learner speaks for a second, then stops.
  Future<void> speaks(WidgetTester tester) async {
    levels = [3000];
    await wait(tester, 10);
    levels = [30];
    await wait(tester, 16);
  }

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        scaffoldMessengerKey: messenger,
        theme: buildTheme(ColorScheme.fromSeed(seedColor: seeds.first.color)),
        home: TalkPage(
          title: 'Marché de nuit',
          role: 'un marchand',
          opening: store.course.local.scenes['Marché de nuit']!.opening,
          ask: (messages) {
            asked.add([for (final m in messages) m['content']!]);
            replies.add(StreamController());
            return replies.last.stream;
          },
          hear: (pcm) {
            hearing.add(StreamController());
            return hearing.last.stream;
          },
        ),
      ),
    );
    await tester.pump();
  }

  /// Leaves the page, and lets the voice's safety timer end.
  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 40));
  }

  Future<void> hears(WidgetTester tester, String text) async {
    hearing.last.add(text);
    hearing.last.close();
    await wait(tester, 2);
  }

  testWidgets('a conversation without touching the phone', (tester) async {
    await open(tester);
    expect(said, ['歡迎！想吃什麼？']);
    expect(calls, isNot(contains('record'))); // not while it speaks
    await spoken(tester);
    expect(calls, contains('record'));
    expect(find.text('À vous !'), findsOneWidget);

    await speaks(tester);
    expect(calls.last, isNot('record'));
    expect(hearing, hasLength(1));
    await hears(tester, ' 我要牛肉麵。 ');
    expect(asked.single.last, '我要牛肉麵。');
    expect(find.text(store.romanize('我要牛肉麵。')!), findsOneWidget);

    replies.last.add('好啊！要辣的嗎？');
    await wait(tester, 1);
    expect(said, hasLength(1)); // not the whole line yet
    replies.last.add('\nD’accord');
    await wait(tester, 1);
    expect(said.last, '好啊！要辣的嗎？'); // before its French is written
    expect(find.textContaining('D’accord'), findsNothing);
    await tester.tap(find.text('Sous-titres'));
    replies.last.add(' ! Épicé ?');
    replies.last.close();
    await wait(tester, 1);
    expect(find.text('D’accord ! Épicé ?'), findsOneWidget);

    await spoken(tester);
    expect(calls.where((c) => c == 'record'), hasLength(2)); // it listens again by itself
    await tester.tap(find.text('Terminer'));
    await tester.pump();
    expect(find.byType(ExampleTile), findsNWidgets(3));
    expect(calls.last, 'awake false');
    await wait(tester, 5);
    expect(calls.last, 'awake false'); // the microphone is closed
    await close(tester);
  });

  testWidgets('misheard: the line and its answer are forgotten, even while the answer is being written', (
    tester,
  ) async {
    await open(tester);
    await spoken(tester);
    await speaks(tester);
    await hears(tester, '易行入路');
    replies.last.add('蛤？你說什麼？\nHein');
    await wait(tester, 1);
    await tester.tap(find.text('Ce n’est pas ce que j’ai dit'));
    await wait(tester, 1);
    expect(replies.last.hasListener, isFalse);
    expect(calls.where((c) => c == 'record'), hasLength(2));
    await speaks(tester);
    expect(hearing, hasLength(2)); // not stuck behind the reply that was dropped
    await hears(tester, '一心一路');
    expect(asked.last, hasLength(3));
    expect(asked.last.last, '一心一路');
    await close(tester);
  });

  testWidgets('pauses: silence, an error, another app; and resumes where it was', (tester) async {
    await open(tester);
    await spoken(tester);
    levels = [30];
    await wait(tester, 85);
    expect(find.textContaining('quand vous êtes prêt'), findsOneWidget);
    expect(calls.sublist(calls.length - 2), unorderedEquals(['stopRecording', 'awake false']));

    await tester.tap(find.byTooltip('Reprendre'));
    await wait(tester, 1);
    await speaks(tester);
    await hears(tester, '我要牛肉麵');
    replies.last.addError('Mémoire insuffisante');
    await wait(tester, 1);
    expect(find.text('Mémoire insuffisante'), findsOneWidget);
    await tester.tap(find.byTooltip('Reprendre')); // asks again what was said
    await wait(tester, 1);
    expect(asked, hasLength(2));
    expect(asked.last.last, '我要牛肉麵');

    for (final s in [AppLifecycleState.inactive, AppLifecycleState.hidden]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await wait(tester, 1);
    expect(replies.last.hasListener, isFalse);
    for (final s in [AppLifecycleState.inactive, AppLifecycleState.resumed]) {
      tester.binding.handleAppLifecycleStateChanged(s);
    }
    await wait(tester, 1);
    expect(find.text('En pause'), findsOneWidget);
    await close(tester);
  });

  testWidgets('without a microphone or a voice', (tester) async {
    refused = PlatformException(code: 'denied');
    hasVoice = false;
    await open(tester);
    await wait(tester, 2);
    expect(find.text('Bienvenue ! Vous voulez manger quoi ?'), findsOneWidget); // read, since it can't be heard
    expect(find.textContaining('autorisez le micro'), findsOneWidget);
    await close(tester);
  });
}
