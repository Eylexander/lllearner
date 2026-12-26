import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

import 'store.dart';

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

/// A conversation with Claude in the app; the words of each reply are imported as they come.
class ChatPage extends StatefulWidget {
  const ChatPage(this.prompt, {super.key});
  final String prompt;

  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> {
  late final msgs = [
    {'role': 'user', 'content': widget.prompt},
  ];
  final input = TextEditingController();
  final scroll = ScrollController();
  bool busy = false;
  String? error;

  @override
  void initState() {
    super.initState();
    _send();
  }

  @override
  void dispose() {
    input.dispose();
    scroll.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final text = await callClaude(msgs);
      if (!mounted) return;
      setState(() => msgs.add({'role': 'assistant', 'content': text}));
      final imported = _import(text);
      if (imported != null) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(imported)));
    } catch (e) {
      if (mounted) setState(() => error = e is String ? e : 'Une erreur est survenue : réessayez');
    }
    if (!mounted) return;
    setState(() => busy = false);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (scroll.hasClients) {
        scroll.animateTo(scroll.position.maxScrollExtent, duration: Durations.medium2, curve: Curves.easeOut);
      }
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
    if (busy || input.text.trim().isEmpty) return;
    msgs.add({'role': 'user', 'content': input.text.trim()});
    input.clear();
    _send();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Assistant')),
      body: Column(
        children: [
          Expanded(
            child: ListView(
              controller: scroll,
              padding: const EdgeInsets.all(16),
              children: [
                // msgs[0] is the long generated prompt: not shown.
                for (final m in msgs.skip(1))
                  Align(
                    alignment: m['role'] == 'user' ? Alignment.centerRight : Alignment.centerLeft,
                    child: Card(
                      color: m['role'] == 'user' ? cs.primaryContainer : null,
                      child: Padding(
                        padding: const EdgeInsets.all(14),
                        child: SelectableText(m['content']!, style: script(16)),
                      ),
                    ),
                  ),
                if (busy)
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: CircularProgressIndicator()),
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
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 8, 8),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: input,
                      minLines: 1,
                      maxLines: 4,
                      style: script(16),
                      decoration: const InputDecoration(hintText: 'Votre réponse', border: OutlineInputBorder()),
                      onSubmitted: (_) => _reply(),
                    ),
                  ),
                  IconButton(tooltip: 'Envoyer', onPressed: _reply, icon: const Icon(Icons.send)),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
