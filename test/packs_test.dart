import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart' as crypto;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lllearner/audio.dart';
import 'package:lllearner/packs.dart';
import 'package:lllearner/settings.dart';
import 'package:lllearner/store.dart';
import 'package:lllearner/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart' hide Row;

void main() {
  final messages = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  HttpOverrides.global = null; // the binding's fake client answers 400 to everything

  late Directory dir;
  late HttpServer server;
  late Future<void> Function(HttpRequest) serve;
  late List<String?> ranges; // of the requests received
  final calls = <String>[]; // to the phone's voice and the clip player
  var free = 1 << 40;
  var clipPlays = true;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('lllearner');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    ranges = [];
    server.listen((r) async {
      ranges.add(r.headers.value('range'));
      try {
        await serve(r);
      } catch (_) {} // the client left
    });
    calls.clear();
    free = 1 << 40;
    clipPlays = true;
    messages.setMockMethodCallHandler(android, (call) async {
      if (call.method == 'freeBytes') return free;
      calls.add(
        call.method == 'playClip' ? 'playClip ${(call.arguments as Map)['speed'].toStringAsFixed(2)}' : call.method,
      );
      return call.method == 'playClip' ? clipPlays : null;
    });
    messages.setMockMethodCallHandler(const MethodChannel('flutter_tts'), (call) async {
      calls.add('tts.${call.method}');
      return 1;
    });
  });
  tearDown(() async {
    packs.dispose();
    packs = Packs(catalog);
    await server.close(force: true);
    dir.deleteSync(recursive: true);
  });

  /// A voice pack's bytes, with one clip.
  Uint8List voice(String key, List<int> ogg) {
    final path = '${dir.path}/source.db';
    sqlite3.open(path)
      ..execute('CREATE TABLE clips(key TEXT PRIMARY KEY, ogg BLOB)')
      ..execute('INSERT INTO clips VALUES (?, ?)', [key, Uint8List.fromList(ogg)])
      ..execute('INSERT INTO clips VALUES (?, ?)', ['padding', Uint8List.fromList(List.filled(300000, 5))])
      ..close();
    final bytes = File(path).readAsBytesSync();
    File(path).deleteSync();
    return bytes;
  }

  Pack pack(List<int> bytes, {int version = 1, String? sha256}) => Pack(
    id: 'test',
    version: version,
    title: 'Voix de test',
    description: 'Des mots',
    url: 'http://127.0.0.1:${server.port}/f',
    bytes: bytes.length,
    sha256: sha256 ?? '${crypto.sha256.convert(bytes)}',
    credits: 'CC0',
    kind: PackKind.voice,
  );

  /// The app started with this catalogue.
  Future<Pack> start(Pack p) async {
    packs.dispose();
    packs = Packs([p]);
    await packs.load(dir: dir.path);
    return p;
  }

  Future<void> whole(HttpRequest r, List<int> bytes) {
    r.response
      ..contentLength = bytes.length
      ..add(bytes);
    return r.response.close();
  }

  Future<void> ranged(HttpRequest r, List<int> bytes) {
    final from = int.parse(RegExp(r'^bytes=(\d+)-$').firstMatch(r.headers.value('range') ?? 'bytes=0-')![1]!);
    if (from == 0) return whole(r, bytes);
    r.response
      ..statusCode = from < bytes.length ? 206 : 416
      ..headers.set('content-range', 'bytes $from-${bytes.length - 1}/${bytes.length}');
    if (from < bytes.length) r.response.add(bytes.sublist(from));
    return r.response.close();
  }

  /// Names in the packs directory, separated by spaces.
  String files() {
    final d = Directory('${dir.path}/packs');
    return d.existsSync() ? [for (final f in d.listSync()) f.uri.pathSegments.last].join(' ') : '';
  }

  void part(Pack p, List<int> bytes) => File('${dir.path}/packs/${p.id}-${p.version}.part')
    ..createSync(recursive: true)
    ..writeAsBytesSync(bytes);

  /// Sends [n] bytes, then nothing until the client leaves.
  Future<void> stall(HttpRequest r, List<int> bytes, int n) async {
    r.response
      ..bufferOutput = false
      ..contentLength = bytes.length
      ..add(bytes.sublist(0, n));
    await r.response.flush();
    await Completer<void>().future;
  }

  Future<void> until(bool Function() done) async {
    while (!done()) {
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
  }

  test('the catalogue: unique ids, HTTPS, real sizes and hashes', () {
    expect(catalog.map((p) => p.id).toSet(), hasLength(catalog.length));
    for (final p in catalog) {
      expect(p.url, startsWith('https://'));
      expect(p.bytes, greaterThan(0));
      expect(p.sha256, matches(RegExp(r'^[0-9a-f]{64}$')));
    }
  });

  test('installs, survives a restart, then deletes', () async {
    final bytes = voice('man:你好', [1, 2, 3]);
    serve = (r) => ranged(r, bytes);
    final p = await start(pack(bytes));
    expect(packs.clip('man:你好'), isNull);
    expect(ranges, isEmpty); // nothing without being asked

    await packs.install(p);
    expect((packs.error(p), packs.installed(p), files()), (null, 1, 'test-1.pack'));
    expect(packs.clip('man:你好'), [1, 2, 3]);
    expect(packs.clip('man:再見'), isNull);

    await start(p);
    expect(packs.clip('man:你好'), [1, 2, 3]);
    packs.delete(p);
    expect((packs.installed(p), packs.clip('man:你好')?.single, files()), (null, null, ''));
  });

  test('resumes where a previous run stopped', () async {
    final bytes = voice('man:你好', [1]);
    serve = (r) => ranged(r, bytes);
    final p = pack(bytes);
    part(p, bytes.sublist(0, 1000));
    await start(p);
    expect(packs.partial(p), 1000);
    await packs.install(p);
    expect((packs.error(p), packs.installed(p), ranges.single), (null, 1, 'bytes=1000-'));
  });

  test('a connection cut short keeps what was received', () async {
    final bytes = voice('man:你好', [1]);
    serve = (r) async {
      final socket = await r.response.detachSocket(writeHeaders: false);
      socket.write('HTTP/1.1 200 OK\r\ncontent-length: ${bytes.length}\r\n\r\n');
      socket.add(bytes.sublist(0, 5000));
      await socket.flush();
      await socket.close();
    };
    final p = await start(pack(bytes));
    await packs.install(p);
    expect(packs.error(p), contains('interrompue'));
    expect((packs.partial(p), packs.installed(p)), (5000, null));
    serve = (r) => ranged(r, bytes);
    await packs.install(p);
    expect((packs.error(p), packs.installed(p), ranges.last), (null, 1, 'bytes=5000-'));
  });

  test('starts over when the server ignores the range, refuses it or sends another one', () async {
    final bytes = voice('man:你好', [1]);
    final p = pack(bytes);
    final answers = <Future<void> Function(HttpRequest)>[
      (r) => whole(r, bytes),
      (r) => r.headers.value('range') == null ? whole(r, bytes) : (r.response..statusCode = 416).close(),
      (r) {
        if (r.headers.value('range') == null) return whole(r, bytes);
        r.response
          ..statusCode = 206
          ..headers.set('content-range', 'bytes 0-${bytes.length - 1}/${bytes.length}')
          ..add(bytes);
        return r.response.close();
      },
    ];
    for (serve in answers) {
      part(p, List.filled(1000, 9));
      await start(p);
      await packs.install(p);
      expect((packs.error(p), packs.installed(p), ranges.first), (null, 1, 'bytes=1000-'));
      packs.delete(p);
      ranges.clear();
    }
  });

  test('a wrong hash or size is refused and removed', () async {
    final bytes = voice('man:你好', [1]);
    serve = (r) => whole(r, bytes);
    var p = await start(pack(bytes, sha256: '0' * 64));
    await packs.install(p);
    expect(packs.error(p), contains('incorrect'));
    expect((packs.installed(p), files()), (null, ''));

    p = await start(pack(bytes.sublist(0, 2000)));
    await packs.install(p);
    expect(packs.error(p), contains('incorrect'));
    expect((packs.installed(p), files()), (null, ''));
  });

  test('clear errors: refused, no network, no space', () async {
    final bytes = voice('man:你好', [1]);
    serve = (r) => (r.response..statusCode = 404).close();
    final p = await start(pack(bytes));
    await packs.install(p);
    expect(packs.error(p), contains('404'));
    free = 1000;
    await packs.install(p);
    expect(packs.error(p), contains('Espace insuffisant'));
    expect(ranges, hasLength(1)); // checked before asking the server
    free = 1 << 40;
    await server.close(force: true);
    await packs.install(p);
    expect(packs.error(p), contains('Connexion impossible'));
  });

  test('cancelling stops at once and leaves nothing', () async {
    final bytes = voice('man:你好', [1]);
    serve = (r) => stall(r, bytes, 5000);
    final p = await start(pack(bytes));
    final install = packs.install(p);
    await until(() => packs.partial(p) == 5000);
    expect(packs.running(p), isTrue);
    packs.cancel(p);
    await install;
    expect((packs.running(p), packs.error(p), files()), (false, null, ''));

    unawaited(until(() => packs.running(p)).then((_) => packs.cancel(p))); // before any answer
    await packs.install(p);
    expect((packs.running(p), packs.error(p), files()), (false, null, ''));

    part(p, [1, 2]); // left by a previous run
    packs.cancel(p);
    expect(files(), isEmpty);
  });

  test('an update keeps the old version until the new one is verified', () async {
    final v1 = voice('man:你好', [1]), v2 = voice('man:你好', [2]);
    serve = (r) => ranged(r, v1);
    await start(pack(v1)).then((p) => packs.install(p));

    serve = (r) => stall(r, v2, 5000);
    var p = await start(pack(v2, version: 2, sha256: '0' * 64));
    expect(packs.installed(p), 1);
    final install = packs.install(p);
    await until(() => packs.partial(p) == 5000);
    expect(packs.clip('man:你好'), [1]);
    packs.cancel(p);
    await install;

    serve = (r) => ranged(r, v2);
    await packs.install(p); // wrong hash
    expect((packs.installed(p), packs.clip('man:你好')?.single, files()), (1, 1, 'test-1.pack'));

    p = await start(pack(v2, version: 2));
    await packs.install(p);
    expect((packs.installed(p), packs.clip('man:你好')?.single, files()), (2, 2, 'test-2.pack'));
  });

  test('files the catalogue no longer offers are removed at launch', () async {
    final p = pack(voice('man:你好', [1]), version: 2);
    part(p, [1]);
    for (final f in ['test-1.part', 'other-1.pack', 'other-1.part']) {
      File('${dir.path}/packs/$f').writeAsBytesSync([1]);
    }
    await start(p);
    expect(files(), 'test-2.part');
  });

  test('speak: the clip if there is one, else the phone’s voice', () async {
    final bytes = voice('man:你好', [1]);
    serve = (r) => whole(r, bytes);
    await start(pack(bytes)).then((p) => packs.install(p));
    Future<List<String>> said(Future<void> Function() speak) async {
      calls.clear();
      await speak();
      return [...calls]..removeWhere((c) => c.contains('stop'));
    }

    const phone = ['tts.setLanguage', 'tts.setSpeechRate', 'tts.speak'];
    expect(await said(() => speak('你好')), ['playClip 1.00']);
    expect(await said(() => speak('你好', slow: true)), ['playClip 0.55']);
    expect(await said(() => speak('再見')), phone);
    expect(await said(() => speakWithPhone('你好')), phone); // to compare the phone's voices
    clipPlays = false;
    expect(await said(() => speak('你好')), ['playClip 1.00', ...phone]);

    // Overtaken while starting: only the last one is heard; stopped: none.
    clipPlays = true;
    expect((await said(() => Future.wait([speak('再見'), speak('你好')]))), isNot(contains('tts.speak')));
    expect((await said(() => Future.wait([speak('再見'), stopSpeech()]))), isNot(contains('tts.speak')));
    calls.clear();
    await stopSpeech();
    expect(calls, unorderedEquals(['tts.stop', 'stopClip']));
  });

  testWidgets('the page: empty, then a pack to download', (tester) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    Widget app(Key key) => MaterialApp(
      key: key,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(2)),
        child: child!,
      ),
      home: const PacksPage(),
    );
    packs = Packs([]);
    await tester.pumpWidget(app(const Key('empty')));
    expect(find.textContaining('Aucun paquet'), findsOneWidget);

    await tester.runAsync(() => start(pack([1, 2, 3])));
    await tester.pumpWidget(app(const Key('one')));
    await tester.scrollUntilVisible(find.text('Télécharger (1\u00a0ko)'), 200);
    expect(find.textContaining('CC0'), findsOneWidget);
    expect(ranges, isEmpty);

    // Deleting asks first: it may be gigabytes to download again.
    final p = pack(voice('man:你好', [1]));
    File('${dir.path}/packs/test-1.pack')
      ..createSync(recursive: true)
      ..writeAsBytesSync(voice('man:你好', [1]));
    await tester.runAsync(() => start(p));
    await tester.pumpWidget(app(const Key('installed')));
    await tester.scrollUntilVisible(find.text('Supprimer'), 200);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Supprimer'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Garder'));
    await tester.pumpAndSettle();
    expect(packs.installed(p), 1);
    await tester.tap(find.text('Supprimer'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Supprimer').last);
    await tester.pumpAndSettle();
    expect(packs.installed(p), isNull);
  });

  testWidgets('importing a backup: refused, declined, then confirmed', (tester) async {
    SharedPreferences.setMockInitialValues({});
    await tester.runAsync(() => store.load(dir: dir.path));
    addTearDown(store.close);
    store.learn(store.byKey('man:你好')!);
    final saved = store.backup();
    store.learn(store.byKey('man:謝謝')!);

    var file = Uint8List.fromList([1, 2, 3]);
    messages.setMockMethodCallHandler(android, (call) async {
      calls.add(call.method);
      return call.method == 'pickFile' ? file : null;
    });
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(ColorScheme.fromSeed(seedColor: seeds.first.color)),
        scaffoldMessengerKey: messenger,
        home: const SettingsPage(),
      ),
    );
    Future<void> import() async {
      await tester.scrollUntilVisible(find.text('Importer une sauvegarde'), 200, maxScrolls: 50);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Importer une sauvegarde'));
      await tester.pumpAndSettle();
    }

    await import();
    expect(find.textContaining('n’est pas une sauvegarde'), findsOneWidget);
    file = utf8.encode(saved);
    await import();
    expect(find.textContaining('Sur ce téléphone : 2 mots appris et 0 ajouté'), findsOneWidget);
    expect(find.textContaining('1 mot appris et 0 ajouté'), findsOneWidget);
    await tester.tap(find.text('Annuler'));
    await tester.pumpAndSettle();
    expect(store.counts.learned, 2);
    await import();
    calls.clear();
    await tester.tap(find.text('Remplacer'));
    await tester.pumpAndSettle();
    expect(store.counts.learned, 1);
    expect(store.byKey('man:謝謝')!.isNew, isTrue);
    expect(calls, contains('setReminder'));
  });

  test('sizes in French', () {
    expect([1, 312400000, 2480000000].map(formatBytes), ['1\u00a0ko', '312\u00a0Mo', '2,5\u00a0Go']);
  });
}
