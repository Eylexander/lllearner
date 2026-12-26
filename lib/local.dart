import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:llamadart/llamadart.dart';

import 'audio.dart' show android;
import 'store.dart';

// The assistant that runs on the phone, without Internet: the language model of an optional pack
// (packs.dart), read by LiteRT-LM through llamadart. Its library must not be loaded below Android 9
// (Packs.blocked): nothing here runs until a model is installed, so not on those phones.

/// The local model's instructions, much shorter than Claude's (coach.dart): a small model follows few
/// rules, and the whole conversation is read again at every answer. [localSystem] fills in the {…}.
const localPrompt = '''
Tu es le professeur particulier d’un francophone qui apprend {langue}. Réponds en français, en texte brut, avec des phrases courtes et simples.
Fais exactement ce qu’il demande. Dans un jeu de rôle, reste dans ton personnage : réponds à ce qu’il vient de dire et fais avancer la scène.
Quand il écrit dans la langue, vérifie d’abord chaque mot : ordre des mots, négation, classificateurs ou particules. S’il y a une faute, donne la phrase corrigée et explique la faute en une phrase ; sinon, ne change rien.
Les entrées « Dictionnaire » viennent de l’app, pas de lui : appuie-toi dessus pour le sens et la prononciation.

L’apprenant :
{profil}''';

/// [localPrompt] for the current course and learner. What to practise comes from the reviews'
/// schedule ([Store.practice]): the model is never asked to choose it.
String localSystem() {
  final about = store.about.trim(), known = store.learned.toList(), practice = store.practice();
  return localPrompt
      .replaceFirst('{langue}', store.course.claude)
      .replaceFirst(
        '{profil}',
        [
          if (about.isNotEmpty) '- Sur lui : ${about.length > 300 ? '${about.substring(0, 300)}…' : about}',
          known.isEmpty
              ? '- Il débute : il ne connaît encore aucun mot.'
              : '- Il connaît ${known.length} mots, dont : ${known.reversed.take(20).map((w) => w.hanzi).join(', ')}',
          if (practice.isNotEmpty) '- À travailler maintenant : ${practice.map(_entry).join(' ; ')}',
          if (store.patterns.isNotEmpty) '- Ses erreurs fréquentes : ${store.patterns.take(3).join(' ; ')}',
        ].join('\n'),
      );
}

String _entry(Word w) => '${w.hanzi} (${w.roman}) = ${w.fr.split(';').take(2).join(';').trim()}';

/// [text] after the dictionary's entries for the course's words in it, except those already given
/// with their pronunciation and single characters, often a piece of a word the deck lacks (台北).
String withEntries(String text) {
  final words = {
    for (final (_, w) in store.segment(text))
      if (w != null && w.hanzi.length > 1 && !text.contains(w.roman)) w,
  };
  return words.isEmpty ? text : 'Dictionnaire :\n${words.take(12).map((w) => '- ${_entry(w)}').join('\n')}\n\n$text';
}

/// A model on the phone, loaded by the first question (off the UI thread, like the answers) and kept
/// in memory until [close].
class LocalModel {
  LocalModel(this.path);
  final String path;
  Future<LlamaEngine>? _engine;
  static Future<void> _closing = Future.value(); // the previous chat's model: never two in memory

  /// The answer, piece by piece; the first piece is empty and means that the model is loaded.
  /// Cancelling the subscription stops the model. Throws user-facing messages.
  Stream<String> ask(List<Map<String, String>> messages) async* {
    final LlamaEngine engine;
    try {
      engine = await (_engine ??= _load());
      await engine.getTokenCount('.'); // the engine reads the file at its first use only
    } catch (e) {
      _engine = null;
      throw e is String ? e : _failure(e, 'Le modèle ne se charge pas : supprimez son paquet, puis téléchargez-le');
    }
    yield '';
    // Past the context's size, the session leaves out the oldest messages.
    final chat = ChatSession(engine, systemPrompt: localSystem());
    for (final m in messages.take(messages.length - 1)) {
      final role = m['role'] == 'user' ? LlamaChatRole.user : LlamaChatRole.assistant;
      chat.addMessage(LlamaChatMessage.fromText(role: role, text: m['content']!));
    }
    yield* chat
        .create(
          [LlamaTextContent(withEntries(messages.last['content']!))],
          params: const GenerationParams(maxTokens: 1536, temp: 0, streamBatchTokenThreshold: 1),
          enableThinking: false,
        )
        .textDeltas()
        .handleError((e) => throw _failure(e, 'L’assistant local s’est arrêté : réessayez'));
  }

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
