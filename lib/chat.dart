import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

import 'local.dart' show sceneLine;
import 'store.dart';
import 'widgets.dart';

/// The text of a Messages API response; throws a user-facing message on errors and refusals.
String replyText(int status, Map body) {
  if (status != 200) {
    throw switch (status) {
      401 || 403 => 'Clé API refusée : vérifiez-la dans les réglages',
      429 => 'Trop de demandes : réessayez dans quelques instants',
      529 => 'L’assistant est surchargé : réessayez dans quelques instants',
      >= 500 => 'Panne du service de l’assistant : réessayez plus tard',
      _ => 'Erreur $status de l’API : ${(body['error'] as Map?)?['message'] ?? 'sans détail'}',
    };
  }
  if (body['stop_reason'] == 'refusal') throw 'L’assistant a refusé de répondre à cette demande';
  return [
    for (final b in body['content'] as List)
      if (b['type'] == 'text') b['text'],
  ].join();
}

/// One Messages API call (raw HTTP: there is no Dart SDK) with the whole conversation.
Future<String> callClaude(List<Map<String, String>> messages) async {
  final http = HttpClient();
  try {
    final req = await http.postUrl(Uri.parse('https://api.anthropic.com/v1/messages'));
    req.headers
      ..contentType = ContentType.json
      ..set('x-api-key', store.apiKey)
      ..set('anthropic-version', '2026-10-21')
      ..set('anthropic-beta', 'server-side-fallback-2026-07-01');
    req.add(
      utf8.encode(
        jsonEncode({
          'model': 'claude-opus-5-5',
          'max_tokens': 16000,
          'output_config': {'effort': 'low'}, // a chat on a phone: speed over depth
          'fallbacks': 'default', // a false-positive refusal is retried on another model
          'system':
              'Tu es le professeur particulier de cet apprenant, chaleureux et exigeant. Tu t’appuies sur son profil '
              'pour que chaque leçon parle de sa vie et de ses intérêts. Ta réponse s’affiche en texte brut sur un '
              'téléphone : pas de tableaux ni de titres markdown, des paragraphes courts.',
          'messages': messages,
        }),
      ),
    );
    final res = await req.close();
    return replyText(res.statusCode, jsonDecode(await res.transform(utf8.decoder).join()) as Map);
  } on IOException {
    throw 'Connexion impossible : vérifiez votre accès à Internet';
  } on FormatException {
    throw 'Réponse illisible du service : réessayez dans quelques instants';
  } finally {
    http.close();
  }
}

Stream<String> _askClaude(List<Map<String, String>> messages) => Stream.fromFuture(callClaude(messages));

/// A conversation with the assistant in the app; the words of each of Claude's replies are imported as they
/// come, never those of a local model.
class ChatPage extends StatefulWidget {
  const ChatPage(
    this.prompt, {
    this.title = 'Assistant',
    this.ask = _askClaude,
    this.close,
    this.local = false,
    this.opening,
    this.header,
    super.key,
  });
  final String prompt, title;
  final Example? opening; // of a local role-play: the first reply; the next ones are read by [sceneLine]
  final Widget? header; // what the only answer is about, shown above it: nothing more can be asked

  /// The next reply, whole or piece by piece; its errors are user-facing messages.
  final Stream<String> Function(List<Map<String, String>> messages) ask;
  final VoidCallback? close; // called when the page closes
  final bool local; // a local model answers (local.dart)

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  late final msgs = [
    {'role': 'user', 'content': widget.prompt},
    if (widget.opening case final o?) {'role': 'assistant', 'content': '${o.hanzi}\n${o.fr}'},
  ];
  final input = TextEditingController();
  final scroll = ScrollController();
  StreamSubscription<String>? reply; // while the assistant answers
  bool ready = false; // the local model is loaded
  String? text; // what it wrote so far, null until its first piece
  String? error;

  @override
  void initState() {
    super.initState();
    if (widget.opening == null) _send();
  }

  @override
  void dispose() {
    reply?.cancel();
    widget.close?.call();
    input.dispose();
    scroll.dispose();
    super.dispose();
  }

  void _send() {
    _show(() => error = null);
    reply = widget
        .ask(msgs)
        .listen(
          (piece) => _show(() {
            ready = true;
            text = (text ?? '') + piece;
          }),
          onError: (e) {
            text = null; // asked again as a whole
            _end(e is String ? e : 'Une erreur est survenue : réessayez');
          },
          onDone: () => _end('L’assistant n’a rien répondu'),
          cancelOnError: true,
        );
  }

  void _stop() {
    reply?.cancel();
    _end('Réponse arrêtée');
  }

  /// Keeps what was written; [failure] is shown if nothing was.
  void _end(String failure) {
    final content = text?.trim() ?? '';
    _show(() {
      reply = text = null;
      if (content.isEmpty) {
        error = failure;
      } else {
        msgs.add({'role': 'assistant', 'content': content});
      }
    });
    if (widget.local) return;
    final imported = _import(content);
    if (imported != null) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(imported)));
  }

  /// Follows the conversation as it grows, unless the learner scrolled up to read.
  void _show(VoidCallback change) {
    final follow = !scroll.hasClients || scroll.position.extentAfter < 80;
    setState(change);
    if (!follow) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (scroll.hasClients) scroll.jumpTo(scroll.position.maxScrollExtent);
    });
  }

  /// Imports the reply's word list, if it has one.
  String? _import(String text) {
    try {
      if (Store.parseDeck(text, lang: store.course.id).isEmpty && Store.parsePatterns(text).isEmpty) return null;
    } catch (_) {
      return null;
    }
    return importDeck(text).message;
  }

  void _reply() {
    if (reply != null || input.text.trim().isEmpty) return;
    msgs.add({'role': 'user', 'content': input.text.trim()});
    input.clear();
    _send();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: Text(widget.title)),
      body: Column(
        children: [
          Expanded(
            child: ListView(
              controller: scroll,
              padding: const EdgeInsets.all(16),
              children: [
                if (widget.header case final h?) Padding(padding: const EdgeInsets.only(bottom: 12), child: h),
                // msgs[0] is the long generated prompt: not shown.
                for (final (i, m) in [
                  ...msgs.skip(1),
                  if (text case final t? when t.isNotEmpty) {'role': 'assistant', 'content': t},
                ].indexed)
                  Align(
                    alignment: m['role'] == 'user' ? Alignment.centerRight : Alignment.centerLeft,
                    child: Card(
                      margin: const EdgeInsets.only(bottom: 8),
                      color: m['role'] == 'user' ? cs.primaryContainer : null,
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: widget.opening != null && m['role'] == 'assistant'
                            ? ExampleTile(
                                i == 0 ? widget.opening! : sceneLine(m['content']!, done: i < msgs.length - 1),
                              )
                            : SelectableText(m['content']!, style: script(16)),
                      ),
                    ),
                  ),
                if (reply != null && (text ?? '').isEmpty)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Card(
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2.5)),
                            const SizedBox(width: 12),
                            Flexible(
                              child: Semantics(
                                liveRegion: true,
                                child: Text(
                                  widget.local && !ready
                                      ? 'Chargement de l’assistant : jusqu’à une minute la première fois…'
                                      : 'L’assistant réfléchit…',
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                if (error != null)
                  ListTile(
                    leading: Icon(Icons.error_outline, color: cs.error),
                    title: Text(error!),
                    trailing: TextButton(onPressed: _send, child: const Text('Réessayer')),
                  ),
              ],
            ),
          ),
          SafeArea(
            child: Column(
              children: [
                if (widget.header == null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 4, 8, 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: input,
                            minLines: 1,
                            maxLines: 4,
                            textInputAction: TextInputAction.send,
                            style: script(16),
                            decoration: const InputDecoration(hintText: 'Votre réponse', border: OutlineInputBorder()),
                            onEditingComplete: () {}, // the keyboard stays for the next reply
                            onSubmitted: (_) => _reply(),
                          ),
                        ),
                        reply == null
                            ? IconButton(tooltip: 'Envoyer', onPressed: _reply, icon: const Icon(Icons.send))
                            : IconButton(
                                tooltip: 'Arrêter',
                                onPressed: _stop,
                                icon: const Icon(Icons.stop_circle_outlined),
                              ),
                      ],
                    ),
                  ),
                if (widget.local)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: Text(
                      '${widget.opening == null ? '' : 'Touchez un mot pour le traduire. '}'
                      'L’assistant peut se tromper.',
                      textAlign: TextAlign.center,
                      style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
