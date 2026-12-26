import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'audio.dart';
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
    this.hear,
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

  /// What the learner says in a recording ([stopRecording]), like [ask]. Null: they can only write.
  final Stream<String> Function(Uint8List pcm)? hear;
  final VoidCallback? close; // called when the page closes
  final bool local; // a local model answers (local.dart)

  @override
  State<ChatPage> createState() => _ChatPageState();
}

/// What one of them said: [mine], the learner's, on the right.
class Bubble extends StatelessWidget {
  const Bubble({required this.mine, required this.child, super.key});
  final bool mine;
  final Widget child;

  @override
  Widget build(BuildContext context) => Align(
    alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
    child: Card(
      margin: const EdgeInsets.only(bottom: 8),
      color: mine ? Theme.of(context).colorScheme.primaryContainer : null,
      child: Padding(padding: const EdgeInsets.all(14), child: child),
    ),
  );
}

enum _Mic { off, starting, on, hearing }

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

  _Mic mic = _Mic.off;
  Timer? limit; // of the recording
  StreamSubscription<String>? hearing; // while the assistant writes down what was said
  AppLifecycleListener? lifecycle;
  String? unheard; // why nothing was written down
  bool spoken = false; // the line being written was said
  bool aloud = false; // so its reply is read aloud

  @override
  void initState() {
    super.initState();
    if (widget.opening == null) _send();
    // Never records behind another app.
    if (widget.hear != null) lifecycle = AppLifecycleListener(onHide: _transcribe);
  }

  @override
  void dispose() {
    lifecycle?.dispose();
    limit?.cancel();
    if (mic == _Mic.on) stopRecording();
    hearing?.cancel();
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
          onDone: () {
            final line = aloud ? sceneLine(text ?? '').hanzi : '';
            _end('L’assistant n’a rien répondu');
            if (line.isNotEmpty) speak(line);
          },
          cancelOnError: true,
        );
  }

  void _stop() {
    reply?.cancel();
    _end('Réponse arrêtée');
  }

  Future<void> _record() async {
    setState(() {
      mic = _Mic.starting;
      unheard = null;
    });
    try {
      await startRecording();
    } on String catch (e) {
      if (mounted) _heard(e);
      return;
    }
    if (!mounted) return stopRecording().ignore();
    limit = Timer(maxRecording, _transcribe);
    setState(() => mic = _Mic.on);
  }

  /// Ends the recording and writes it down in the text field, for the learner to check and send.
  Future<void> _transcribe() async {
    if (mic != _Mic.on) return;
    limit?.cancel();
    setState(() => mic = _Mic.hearing);
    final pcm = await stopRecording();
    if (!mounted || mic != _Mic.hearing) return; // closed or stopped meanwhile
    final line = StringBuffer();
    hearing = widget.hear!(pcm).listen(
      (piece) {
        setState(() => ready = true);
        line.write(piece);
      },
      onError: (e) => _heard(e is String ? e : 'Une erreur est survenue : réessayez'),
      onDone: () {
        final said = '$line'.trim().replaceAll(RegExp(r'\s+'), ' ');
        if (said.isEmpty) return _heard('Rien entendu : réessayez');
        input.value = TextEditingValue(
          text: said,
          selection: TextSelection.collapsed(offset: said.length),
        );
        spoken = true;
        _heard();
      },
      cancelOnError: true,
    );
  }

  /// The microphone can be used again; [failure] is shown under it (a snackbar would cover it).
  void _heard([String? failure]) {
    hearing?.cancel();
    hearing = null;
    setState(() {
      mic = _Mic.off;
      unheard = failure;
    });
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
    if (reply != null || mic != _Mic.off || input.text.trim().isEmpty) return;
    aloud = spoken;
    spoken = false;
    unheard = null;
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
                  Bubble(
                    mine: m['role'] == 'user',
                    child: widget.opening != null && m['role'] == 'assistant'
                        ? ExampleTile(i == 0 ? widget.opening! : sceneLine(m['content']!, done: i < msgs.length - 1))
                        : SelectableText(m['content']!, style: script(16)),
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
                    trailing: TextButton(onPressed: mic == _Mic.off ? _send : null, child: const Text('Réessayer')),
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
                            readOnly: mic != _Mic.off, // what is heard replaces the text
                            minLines: 1,
                            maxLines: 4,
                            textInputAction: TextInputAction.send,
                            style: script(16),
                            decoration: const InputDecoration(hintText: 'Votre réponse', border: OutlineInputBorder()),
                            onEditingComplete: () {}, // the keyboard stays for the next reply
                            onSubmitted: (_) => _reply(),
                            onChanged: (s) {
                              if (spoken && s.isEmpty) setState(() => spoken = false);
                            },
                          ),
                        ),
                        if (widget.hear != null)
                          switch (mic) {
                            _Mic.on => IconButton.filled(
                              tooltip: 'Terminer',
                              onPressed: _transcribe,
                              icon: const Icon(Icons.stop),
                            ),
                            _Mic.hearing => const Padding(
                              padding: EdgeInsets.all(14),
                              child: SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2.5)),
                            ),
                            _ => IconButton(
                              tooltip: 'Parler',
                              onPressed: mic == _Mic.off && reply == null ? _record : null,
                              icon: const Icon(Icons.mic),
                            ),
                          },
                        reply == null && mic != _Mic.hearing
                            ? IconButton(
                                tooltip: 'Envoyer',
                                onPressed: mic == _Mic.off ? _reply : null,
                                icon: const Icon(Icons.send),
                              )
                            : IconButton(
                                tooltip: 'Arrêter',
                                onPressed: mic == _Mic.hearing ? _heard : _stop,
                                icon: const Icon(Icons.stop_circle_outlined),
                              ),
                      ],
                    ),
                  ),
                if (widget.local)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        switch (mic) {
                          _Mic.on => 'Parlez, puis touchez le carré pour terminer.',
                          _Mic.hearing =>
                            ready
                                ? 'L’assistant écrit ce que vous avez dit…'
                                : 'Chargement de l’assistant : jusqu’à une minute la première fois…',
                          _ when unheard != null => unheard!,
                          _ when spoken => 'Vérifiez votre phrase avant de l’envoyer : l’assistant entend parfois mal.',
                          _ =>
                            '${widget.opening == null ? '' : 'Touchez un mot pour le traduire. '}'
                                'L’assistant peut se tromper.',
                        },
                        textAlign: TextAlign.center,
                        style: tt.bodySmall?.copyWith(color: unheard == null ? cs.onSurfaceVariant : cs.error),
                      ),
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
