import 'package:flutter/material.dart';

import 'course_local.dart';
import 'store.dart';

/// "Correct my sentence" with the local model: shows only known errors, found by the course's rules or by its
/// filter on the model's version, with the app's own explanations.
class CorrectionPage extends StatefulWidget {
  const CorrectionPage(this.sentence, {required this.fix, this.close, super.key});
  final String sentence;
  final Future<String?> Function(String sentence) fix; // the model's version; its errors are user-facing messages
  final VoidCallback? close; // called when the page closes

  @override
  State<CorrectionPage> createState() => _CorrectionPageState();
}

class _CorrectionPageState extends State<CorrectionPage> {
  late final input = TextEditingController(text: widget.sentence);
  bool busy = false;
  String? error; // found: a key of [explanations]
  String? corrected;
  String? message; // when nothing was found, or the model failed

  @override
  void initState() {
    super.initState();
    _check();
  }

  @override
  void dispose() {
    widget.close?.call();
    input.dispose();
    super.dispose();
  }

  Future<void> _check() async {
    final c = store.course, sentence = input.text.trim();
    if (busy || sentence.isEmpty) return;
    if (!sentence.contains(RegExp('[一-鿿가-힣]'))) {
      return setState(() {
        error = corrected = null;
        message =
            'Écrivez la phrase en ${c.writing} : l’assistant hors ligne ne relit pas ${c.hasTones ? 'le pinyin' : 'la romanisation'}.';
      });
    }
    setState(() {
      busy = true;
      error = c.local.findError(sentence);
      corrected = message = null;
    });
    Fix? fix;
    String? failure;
    try {
      final version = await widget.fix(sentence);
      if (version != null) fix = c.local.filter(sentence, version);
    } catch (e) {
      failure = e is String ? e : 'Une erreur est survenue : réessayez';
    }
    if (!mounted) return;
    setState(() {
      busy = false;
      if (fix case (error: final e, sentence: final s)?) {
        error = e;
        corrected = s;
      }
      message =
          failure ??
          (error == null
              ? 'Aucune erreur repérée. Cela ne garantit pas que la phrase est juste : seules quelques fautes fréquentes '
                    'sont reconnues.'
              : null);
    });
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    return Scaffold(
      appBar: AppBar(title: const Text('Corriger ma phrase')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: input,
            style: script(18),
            decoration: const InputDecoration(border: OutlineInputBorder()),
            onSubmitted: (_) => _check(),
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: busy ? null : _check,
            icon: const Icon(Icons.spellcheck),
            label: const Text('Vérifier'),
          ),
          const SizedBox(height: 16),
          if (error != null)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(corrected == null ? 'À vérifier' : 'Correction proposée', style: tt.titleMedium),
                    if (corrected case final s?)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: SelectableText(s, style: script(22, color: cs.primary)),
                      ),
                    const SizedBox(height: 8),
                    Text(explanations[error]!, style: script(16)),
                  ],
                ),
              ),
            ),
          if (busy)
            Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                children: [
                  const CircularProgressIndicator(),
                  const SizedBox(height: 16),
                  Semantics(
                    liveRegion: true,
                    child: const Text(
                      'L’assistant relit la phrase : jusqu’à une minute la première fois…',
                      textAlign: TextAlign.center,
                    ),
                  ),
                ],
              ),
            ),
          if (message case final m?) Semantics(liveRegion: true, child: Text(m, style: tt.bodyLarge)),
        ],
      ),
    );
  }
}
