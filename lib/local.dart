import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:llamadart/llamadart.dart';

import 'audio.dart' show android;
import 'course_local.dart';
import 'store.dart';

// The assistant that runs on the phone, without Internet: the language model of an optional pack
// (packs.dart), read by LiteRT-LM through llamadart. Its library must not be loaded below Android 9
// (Packs.blocked): nothing here runs until a model is installed, so not on those phones.

/// The instructions to explain a word, much shorter than Claude's (coach.dart): a small model follows few
/// rules. [localSystem] fills in the {…}. Role-plays and corrections have their own (course_local.dart).
const localPrompt = '''
Tu es le professeur particulier d’un francophone qui apprend {langue}. Réponds en français, en texte brut, avec des phrases courtes et simples.
{ecriture}
Fais exactement ce qu’il demande, sans rien ajouter.
Tu te trompes parfois en grammaire. N’explique une règle que si tu en es sûr, et ne dis jamais qu’une phrase est correcte ou naturelle : l’app a un outil « Corriger ma phrase » pour cela.

L’apprenant :
{profil}''';

/// [localPrompt] for the current course and learner. What to practise comes from the reviews'
/// schedule ([Store.practice]): the model is never asked to choose it.
String localSystem() {
  final about = store.about.trim(), known = store.learned.toList(), practice = store.practice();
  return localPrompt
      .replaceFirst('{langue}', store.course.claude)
      .replaceFirst('{ecriture}', store.course.local.writing)
      .replaceFirst(
        '{profil}',
        [
          if (about.isNotEmpty) '- Sur lui : ${about.length > 300 ? '${about.substring(0, 300)}…' : about}',
          known.isEmpty
              ? '- Il débute : il ne connaît encore aucun mot.'
              : '- Il connaît ${known.length} mots, dont : ${known.reversed.take(20).map((w) => w.hanzi).join(', ')}',
          if (practice.isNotEmpty) '- À travailler maintenant : ${practice.map(entry).join(' ; ')}',
        ].join('\n'),
      );
}

/// 牛肉麵 (niúròu miàn) = Soupe de nouilles au bœuf
String entry(Word w) => '${w.hanzi} (${w.roman}) = ${w.fr.split(';').take(3).join(';').trim()}';

/// What the model reads again at each line of a role-play: the start (the scene's first line) and the
/// latest exchanges, up to about [chars] characters, so that long conversations don't slow it down.
List<Map<String, String>> recent(List<Map<String, String>> messages, {int chars = 1500}) {
  int length(int i) => messages[i]['content']!.length;
  var i = messages.length - 1, n = 0;
  while (i > 2 && (n += length(i - 1) + length(i - 2)) <= chars) {
    i -= 2;
  }
  return i <= 2 ? messages : [...messages.take(2), ...messages.skip(i)];
}

/// A role-play's line, as the model writes it: the line, then its French translation (once [done], since
/// it comes last). The model often romanizes wrong: that comes from the deck.
Example sceneLine(String reply, {bool done = true}) {
  final lines = [
    for (final l in reply.split('\n'))
      if (l.trim().isNotEmpty) l.trim().replaceFirst(RegExp(r'^\d\. *'), ''),
  ];
  final line = lines.firstOrNull ?? '';
  final fr = done && lines.length > 1 && store.course.local.translates ? lines.last : '';
  return (hanzi: line, roman: store.romanize(line) ?? '', fr: fr);
}

/// A recording ([stopRecording]) as the model hears it best: a WAV file at full volume, with half a second of
/// silence on each side, or it often misses the first syllable. Null if nothing was said.
Uint8List? wav(Uint8List pcm) {
  final sound = Uint8List.fromList(pcm).buffer.asInt16List(0, pcm.length ~/ 2);
  final peak = sound.fold(0, (m, s) => max(m, s.abs()));
  // shortcut: a volume threshold, which a noisy room passes; detect speech if the model invents sentences.
  if (sound.length < _rate ~/ 4 || peak < 300) return null;
  const header = 44, silence = _rate ~/ 2;
  final data = 2 * (sound.length + 2 * silence);
  final file = ByteData(header + data);
  void tag(int at, String s) => file.buffer.asUint8List().setAll(at, ascii.encode(s));
  tag(0, 'RIFF');
  file.setUint32(4, header - 8 + data, Endian.little);
  tag(8, 'WAVEfmt ');
  file.setUint32(16, 16, Endian.little);
  file.setUint16(20, 1, Endian.little); // PCM
  file.setUint16(22, 1, Endian.little); // mono
  file.setUint32(24, _rate, Endian.little);
  file.setUint32(28, 2 * _rate, Endian.little);
  file.setUint16(32, 2, Endian.little);
  file.setUint16(34, 16, Endian.little);
  tag(36, 'data');
  file.setUint32(40, data, Endian.little);
  for (final (i, s) in sound.indexed) {
    file.setInt16(header + 2 * (silence + i), (s * 29000 / peak).round(), Endian.little);
  }
  return file.buffer.asUint8List();
}

const _rate = 16000;

/// A model on the phone, loaded by the first question (off the UI thread, like the answers) and kept
/// in memory until [close].
class LocalModel {
  LocalModel(this.path);
  final String path;
  Future<LlamaEngine>? _engine;
  static Future<void> _closing = Future.value(); // the previous chat's model: never two in memory

  /// The answer to [messages] with the instructions of [system], piece by piece; the first piece is empty
  /// and means that the model is loaded. Cancelling the subscription stops the model. Throws
  /// user-facing messages. [schema]: of the JSON to answer with, where the engine can enforce one.
  Stream<String> ask(String system, List<Map<String, String>> messages, {Map<String, dynamic>? schema}) {
    LlamaChatMessage message(LlamaChatRole role, String text) => LlamaChatMessage.fromText(role: role, text: text);
    return _answer([
      message(LlamaChatRole.system, system),
      for (final m in messages)
        message(m['role'] == 'user' ? LlamaChatRole.user : LlamaChatRole.assistant, m['content']!),
    ], schema);
  }

  Stream<String> _answer(List<LlamaChatMessage> messages, [Map<String, dynamic>? schema]) async* {
    final LlamaEngine engine;
    Map<String, dynamic>? json;
    try {
      engine = await (_engine ??= _load());
      await engine.getTokenCount('.'); // the engine reads the file at its first use only
      if (schema != null && (await engine.capabilities).supportsStructuredOutput) {
        json = LlamaStructuredOutput.jsonSchema(schema: schema, decoder: (j) => j).responseFormat;
      }
    } catch (e) {
      _engine = null;
      throw e is String ? e : _failure(e, 'Le modèle ne se charge pas : supprimez son paquet, puis téléchargez-le');
    }
    yield '';
    yield* engine
        .create(
          messages,
          params: const GenerationParams(maxTokens: 512, temp: 0, streamBatchTokenThreshold: 1),
          enableThinking: false,
          responseFormat: json,
        )
        .textDeltas()
        .handleError((e) => throw _failure(e, 'L’assistant local s’est arrêté : réessayez'));
  }

  /// When to use a word. One answer only: asked to go on, the model invents pronunciations and mixes
  /// languages. The request names the language and forbids romanization, or it does the same here.
  Stream<String> explain(Word w) => ask(localSystem(), [
    {
      'role': 'user',
      'content':
          'Explique-moi en français, en trois phrases courtes et sans romanisation, quand on emploie ce mot : '
          '${entry(w)}.',
    },
  ]);

  /// The next line of a role-play.
  Stream<String> play(Scene scene, List<Map<String, String>> messages) => ask(
    store.course.local.scene.replaceFirst('{personnage}', scene.role).replaceFirst('{lieu}', scene.place),
    recent(messages),
  );

  /// What the learner says in a recording ([stopRecording]). Often wrong by a word or two, even with native
  /// speakers: always let them check it. The engine restarts between hearing and writing (half a second on a PC).
  Stream<String> hear(Uint8List pcm) async* {
    final sound = wav(pcm);
    if (sound == null) throw 'Rien entendu : parlez plus près du micro';
    yield* _answer([
      LlamaChatMessage.withContent(
        role: LlamaChatRole.user,
        content: [
          LlamaTextContent(store.course.local.hear),
          LlamaAudioContent(bytes: sound),
        ],
      ),
    ]);
  }

  /// The model's version of a sentence, for [LocalCourse.filter] only: on its own, it can't be trusted. Null
  /// if it can't be read.
  Future<String?> correct(String sentence) async {
    final c = store.course.local;
    final answer = StringBuffer();
    final pieces = ask(c.correct, [
      for (final (before, after, why) in c.turns) ...[
        {'role': 'user', 'content': before},
        {'role': 'assistant', 'content': '{"correction": ${jsonEncode(after)}, "explication": ${jsonEncode(why)}}'},
      ],
      {'role': 'user', 'content': sentence},
    ], schema: _correction);
    await for (final piece in pieces) {
      answer.write(piece);
      final m = RegExp(r'"correction"\s*:\s*("(?:[^"\\]|\\.)*")').firstMatch('$answer');
      if (m == null) continue;
      try {
        return jsonDecode(m[1]!); // stops the model: its explanation isn't used
      } on FormatException {
        return null;
      }
    }
    return null;
  }

  static const _correction = {
    'type': 'object',
    'properties': {
      'correction': {'type': 'string'},
      'explication': {'type': 'string'},
    },
    'required': ['correction', 'explication'],
    'additionalProperties': false,
  };

  Future<LlamaEngine> _load() async {
    await _closing;
    if (!File(path).existsSync()) throw 'Modèle introuvable : téléchargez à nouveau son paquet dans les réglages';
    final device = await android.invokeMapMethod<String, Object?>('device');
    if (device?['free'] case final int free when free < 1500000000) throw _memory;
    return LlamaEngine.load(
      LlamaModel(ModelSource.path(path)),
      // The CPU: on phones, it loads in seconds where the GPU takes half a minute, and writes as fast.
      params: LiteRtLmModelParams(contextSize: 4096, device: ComputeDevice.cpu, cacheDir: '$path.cache'),
    );
  }

  static const _memory = 'Mémoire insuffisante : fermez d’autres apps, puis réessayez';

  static String _failure(Object e, String message) {
    debugPrint('$e');
    return RegExp('memory|alloc', caseSensitive: false).hasMatch('$e') ? _memory : message;
  }

  /// Frees the memory, once the model has finished loading if it was.
  void close() => _closing = () async {
    try {
      await (await _engine)?.dispose();
    } catch (e) {
      debugPrint('$e');
    }
  }();
}
