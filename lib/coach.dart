import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import 'chat.dart';
import 'correction.dart';
import 'course_local.dart';
import 'fiche.dart';
import 'local.dart';
import 'packs.dart';
import 'store.dart';

// A local model (local.dart) answers in `ChatPage` too, offline, if its pack is installed. Otherwise,
// two ways to reach Claude. With an API key (settings), `ChatPage` talks to the Messages
// API in the app and imports the words of each reply itself. Without one, `openClaude`
// (MainActivity.kt) opens the Claude app with a prefilled prompt, and replies come back
// through the Android share menu ("sharedText") or by pasting, then `importDeck`.
// A subscription token (`claude setup-token`) can't be used here: Anthropic only allows
// those in Claude Code and its own apps.
const claude = MethodChannel('lllearner/claude');

String get _deckFormat =>
    'Termine par un bloc de code JSON contenant un tableau des nouveaux mots, au format exact : '
    '[{"lang": "${store.course.id}", "hanzi": "…", "roman": "…", "fr": "…", "tag": "…"}] '
    '(hanzi = l’écriture du mot, roman = ${store.course.romanization}${store.course.hasTones ? ' avec tons' : ''}, '
    'tag = thème court en français), '
    "pour que je puisse l'importer dans mon application.";

// The tutoring rules of m98/fluent: one exercise at a time, no leaked answers, graded
// feedback, and recurring errors sent back as `{"erreur"}` entries (parsePatterns), which
// the profile then hands to every later session.
const _rules = '''Règles de la séance :
- Exercices un par un : pose une seule question, puis arrête-toi et attends ma réponse. Ne donne jamais la réponse ni un indice qui la trahit dans la question.
- À chacune de mes réponses : une note sur 10, les erreurs (grave, moyenne ou mineure) expliquées en une phrase, puis la version correcte, que je recopierai.
- Quand tu repères une erreur récurrente ou révélatrice (ton, ordre des mots, particule, mot mal choisi…), termine ta réponse par un bloc de code JSON [{"erreur": "description courte et précise, en français, avec un exemple"}] (dans le même tableau que les nouveaux mots s'il y en a), pour que mon application la garde en mémoire. Ne renvoie pas une erreur déjà listée dans mon profil.''';

String _profile() {
  final c = store.course;
  final seen = store.learned.toList();
  final hard = (seen.where((w) => w.weak).toList()..sort((a, b) => b.lapses.compareTo(a.lapses))).take(12);
  final recent = store.mistakes.map(store.byKey).whereType<Word>().take(10);
  String fmt(Word w) => '${w.hanzi} (${w.roman}, « ${w.fr} »)';
  final next = store.nextLesson;
  return '''Mon profil d'apprenant :
- Francophone, j'apprends ${c.claude}. Réponds-moi en français.
${store.about.trim().isEmpty ? '' : '- À propos de moi (adapte tes exemples, thèmes et mots à ça) : ${store.about.trim()}\n'}- Mots appris : ${seen.length}/${store.words.length}, dont ${seen.where((w) => w.mastered).length} maîtrisés. Série : ${store.streak} jour(s).
- Où j'en suis dans le cours : ${next == null ? 'tout vu' : '${next.unit.section}, ${next.unit.name}'}.
- Derniers mots appris : ${seen.reversed.take(12).map((w) => w.hanzi).join('、')}.
- Mots difficiles : ${hard.isEmpty ? "aucun pour l'instant" : hard.map(fmt).join(', ')}.
- Erreurs récentes : ${recent.isEmpty ? 'aucune' : recent.map(fmt).join(', ')}.
- Erreurs récurrentes notées lors de nos séances : ${store.patterns.isEmpty ? 'aucune pour l’instant' : store.patterns.join(' ; ')}.''';
}

enum Assistant { claudeApp, claudeApi, local }

Assistant get _claude => store.apiKey.isEmpty ? Assistant.claudeApp : Assistant.claudeApi;

/// The one that answers: with a local model, the learner's choice, or the model until they choose if
/// there's no API key.
Assistant get assistant =>
    packs.model != null && (store.preferLocal ?? store.apiKey.isEmpty) ? Assistant.local : _claude;

/// Opens a page that uses the local model.
void _openLocal(Widget Function(LocalModel model) page) {
  final model = LocalModel(packs.model!);
  navigator.currentState?.push(MaterialPageRoute(builder: (_) => page(model)));
}

/// The local model's explanation of a word, under what the dictionary says of it.
void explainWord(Word w) => _openLocal(
  (model) => ChatPage(
    '', // explain() asks
    ask: (_) => model.explain(w),
    close: model.close,
    local: true,
    header: WordCard(w),
  ),
);

/// A role-play with the local model, from a fixed first line.
void playScene(Scene scene) => _openLocal(
  (model) => ChatPage(
    '(La scène commence.)',
    ask: (messages) => model.play(scene, messages),
    close: model.close,
    local: true,
    opening: scene.opening,
  ),
);

/// Opens Claude with [task] and the learner's profile: in the app with an API key, else in the Claude app.
Future<void> askClaude(String task) async {
  final prompt = '${_profile()}\n\n$_rules\n\n$task';
  if (_claude == Assistant.claudeApi) {
    navigator.currentState?.push(MaterialPageRoute(builder: (_) => ChatPage(prompt)));
    return;
  }
  if (await claude.invokeMethod<bool>('openClaude', prompt).catchError((_) => false) ?? false) return;
  // Assistant app not installed (or refused the intent): generic share sheet.
  await Clipboard.setData(ClipboardData(text: prompt));
  messenger.currentState
    ?..hideCurrentSnackBar()
    ..showSnackBar(const SnackBar(content: Text('App Claude introuvable : message copié')));
  await SharePlus.instance.share(ShareParams(text: prompt));
}

/// The "Assistant" tab.
class CoachTab extends StatefulWidget {
  const CoachTab({super.key});

  @override
  State<CoachTab> createState() => _CoachTabState();
}

class _CoachTabState extends State<CoachTab> {
  final sentence = TextEditingController();
  final deck = TextEditingController();
  String? model = packs.model;

  @override
  void initState() {
    super.initState();
    packs.addListener(_packsChanged);
  }

  /// Rebuilds when a model is installed or deleted, not at each piece of a download.
  void _packsChanged() {
    if (packs.model != model) setState(() => model = packs.model);
  }

  @override
  void dispose() {
    packs.removeListener(_packsChanged);
    sentence.dispose();
    deck.dispose();
    super.dispose();
  }

  void _snack(String msg) => ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(msg)));

  void import() {
    final (:ok, :message) = importDeck(deck.text);
    _snack(message);
    if (!ok) return;
    deck.clear();
    FocusScope.of(context).unfocus();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final c = store.course;
    final local = assistant == Assistant.local;
    final forClaude = [
      _Action(
        icon: Icons.auto_stories,
        title: 'Leçon sur mesure',
        subtitle: 'Vos mots difficiles en contexte, et 8 nouveaux mots à importer',
        onTap: () => askClaude(
          'Crée-moi une leçon de 15 minutes adaptée à ce profil : réutilise mes mots difficiles dans des phrases, '
          'introduis 8 nouveaux mots utiles au quotidien, puis un court dialogue avec ${c.romanization} et '
          'traduction, et enfin 3 petits exercices. $_deckFormat',
        ),
      ),
      _Action(
        icon: Icons.psychology,
        title: 'Expliquer mes erreurs',
        subtitle: 'Moyens mnémotechniques, pièges de ${c.hasTones ? 'tons' : 'prononciation'}, exemples',
        onTap: () => askClaude(
          'Explique-moi mes erreurs récentes et mes mots difficiles : pour chacun, un moyen mnémotechnique'
          '${c.hasCharacters ? ' (décomposition des caractères)' : ''}, le piège de prononciation'
          '${c.hasTones ? ' ou de ton' : ''}, et 2 phrases d’exemple. '
          'Termine par un mini-quiz de 5 questions.',
        ),
      ),
      _Action(
        icon: Icons.fitness_center,
        title: 'Entraînement ciblé',
        subtitle: 'Exercices un par un sur vos erreurs récurrentes, notés sur 10',
        onTap: () => askClaude(
          'Fais-moi une séance d’entraînement de 15 minutes sur mes erreurs récurrentes (à défaut, sur mes mots '
          'difficiles) : un échauffement facile, deux séries d’exercices ciblés sur les erreurs les plus fréquentes '
          '(traduction du français, phrase à corriger, phrase à compléter, ${c.hasTones ? 'tons, ' : ''}en variant), '
          'puis une tâche d’intégration : écrire 2 ou 3 phrases sur ma vie qui les mobilisent. Adapte la difficulté : '
          'plus dur si je réussis, plus simple après deux échecs. À la fin, fais le bilan : quelles erreurs je '
          'maîtrise maintenant, lesquelles restent à travailler.',
        ),
      ),
      _Action(
        icon: Icons.menu_book,
        title: 'Petite histoire',
        subtitle: 'Un court texte avec uniquement les mots que je connais',
        onTap: () => askClaude(
          'Écris une très courte histoire (6 à 8 phrases) en utilisant presque uniquement mes derniers mots '
          'appris et des mots plus simples. Donne chaque phrase en ${c.writing}, puis en ${c.romanization}, puis '
          'en français, et pose-moi 3 questions de compréhension à la fin.',
        ),
      ),
    ];

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Text(switch (assistant) {
            Assistant.claudeApp =>
              'Choisissez une activité : l’assistant s’ouvre avec un message prêt, qui contient votre profil (mots '
                  'difficiles, erreurs récentes). Pour récupérer de nouveaux mots, partagez ensuite la réponse de '
                  'l’assistant vers LLLearner. Avec une clé API Claude ou l’assistant hors ligne (réglages), tout se '
                  'passe dans l’app.',
            Assistant.claudeApi =>
              'Choisissez une activité : l’assistant répond ici, à partir de votre profil (ce que vous écrivez ci-dessous, '
                  'mots difficiles, erreurs récentes). Les nouveaux mots qu’il propose deviennent vos prochaines leçons.',
            Assistant.local =>
              'Choisissez une activité : l’assistant répond ici, sans Internet. Il est moins sûr que Claude : il fait la '
                  'conversation, repère les fautes les plus fréquentes et explique un mot depuis sa fiche.',
          }, style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant)),
        ),
        const SizedBox(height: 16),
        if (model != null) ...[
          SegmentedButton(
            segments: const [
              ButtonSegment(value: false, label: Text('Claude')),
              ButtonSegment(value: true, label: Text('Hors ligne')),
            ],
            selected: {local},
            onSelectionChanged: (s) => store.set(() => store.preferLocal = s.single),
          ),
          const SizedBox(height: 16),
        ],
        TextFormField(
          initialValue: store.about,
          minLines: 2,
          maxLines: 5,
          decoration: const InputDecoration(
            labelText: 'À propos de moi',
            hintText: 'Pourquoi vous apprenez, vos centres d’intérêt, votre métier, un voyage prévu…',
            border: OutlineInputBorder(),
          ),
          onChanged: store.setAbout,
          onTapOutside: (_) => FocusScope.of(context).unfocus(),
        ),
        const SizedBox(height: 16),
        if (store.patterns.isNotEmpty) ...[
          Card(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 16, 8, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Erreurs à travailler', style: tt.titleMedium),
                  Text('Notées par l’assistant pendant vos séances', style: tt.bodySmall),
                  for (final p in store.patterns)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      dense: true,
                      title: Text(p, style: script(14)),
                      trailing: IconButton(
                        tooltip: 'Corrigée',
                        icon: const Icon(Icons.check),
                        onPressed: () => store.dropPattern(p),
                      ),
                    ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
        ],
        if (!local) ...forClaude,
        const SizedBox(height: 4),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.forum, color: cs.primary),
                    const SizedBox(width: 12),
                    Text('Conversation', style: tt.titleMedium),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  local
                      ? 'Jeu de rôle, sans corrections : pour elles, voyez « Corriger ma phrase »'
                      : 'Jeu de rôle avec corrections à chaque réplique',
                  style: tt.bodySmall,
                ),
                const SizedBox(height: 12),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    for (final MapEntry(key: label, value: where) in c.scenarios.entries)
                      ActionChip(
                        label: Text(label),
                        onPressed: () => local
                            ? playScene(c.local.scenes[label]!)
                            : askClaude(
                                'Jouons une conversation $where. Tu joues mon interlocuteur, moi l’apprenant. Règles : une '
                                'seule réplique à la fois, simple et adaptée à mon niveau (réutilise mes mots), avec '
                                '${c.romanization} et la traduction française entre parenthèses. Après chacune de mes '
                                'réponses, corrige brièvement mes erreurs (${c.hasTones ? 'tons, ' : ''}grammaire, tournure '
                                'plus naturelle) avant '
                                'de continuer. Commence !',
                              ),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.spellcheck, color: cs.primary),
                    const SizedBox(width: 12),
                    Text('Corriger ma phrase', style: tt.titleMedium),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: sentence,
                  style: script(18),
                  decoration: InputDecoration(hintText: c.sentenceHint, border: const OutlineInputBorder()),
                ),
                const SizedBox(height: 12),
                FilledButton.tonalIcon(
                  onPressed: () {
                    if (sentence.text.trim().isEmpty) return;
                    if (local) return _openLocal((m) => CorrectionPage(sentence.text, fix: m.correct, close: m.close));
                    askClaude(
                      'Corrige cette phrase que j’ai écrite (${c.writing} et/ou ${c.romanization}) : '
                      '« ${sentence.text.trim()} ». Explique les erreurs en français (${c.hasTones ? 'tons, ' : ''}'
                      'grammaire, mot plus naturel ${c.region}), donne la version la plus naturelle '
                      '(${c.writing} + ${c.romanization}) et '
                      'une variante.',
                    );
                  },
                  icon: const Icon(Icons.send),
                  label: const Text('Envoyer à l’assistant'),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        if (local) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 8, 4, 12),
            child: Text(
              'L’assistant hors ligne n’est pas assez fiable pour les activités suivantes : elles s’ouvrent dans Claude.',
              style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
            ),
          ),
          ...forClaude,
        ],
        Card(
          color: cs.secondaryContainer,
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.download, color: cs.onSecondaryContainer),
                    const SizedBox(width: 12),
                    Text(
                      'Importer les mots de l’assistant',
                      style: tt.titleMedium?.copyWith(color: cs.onSecondaryContainer),
                    ),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  'Le plus simple : dans l’app Claude, partagez la réponse vers LLLearner. Sinon, collez-la ici. Les mots '
                  'importés deviennent vos prochaines leçons.',
                  style: tt.bodySmall?.copyWith(color: cs.onSecondaryContainer),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: deck,
                  minLines: 3,
                  maxLines: 6,
                  decoration: InputDecoration(
                    hintText: '[{"hanzi": "${c.greetings[1].$1}", "roman": "${c.greetings[1].$2}", …}]',
                    border: const OutlineInputBorder(),
                    filled: true,
                    fillColor: cs.surface,
                    suffixIcon: IconButton(
                      tooltip: 'Coller',
                      icon: const Icon(Icons.content_paste),
                      onPressed: () async => deck.text = (await Clipboard.getData('text/plain'))?.text ?? '',
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                FilledButton.icon(onPressed: import, icon: const Icon(Icons.add), label: const Text('Importer')),
              ],
            ),
          ),
        ),
      ],
    );
  }
}

class _Action extends StatelessWidget {
  const _Action({required this.icon, required this.title, required this.subtitle, required this.onTap});
  final IconData icon;
  final String title, subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Card(
        clipBehavior: Clip.antiAlias,
        child: ListTile(
          onTap: onTap,
          contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
          leading: CircleAvatar(
            backgroundColor: cs.primaryContainer,
            child: Icon(icon, color: cs.onPrimaryContainer),
          ),
          title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
          subtitle: Text(subtitle),
          trailing: Icon(_claude == Assistant.claudeApp ? Icons.open_in_new : Icons.chevron_right),
        ),
      ),
    );
  }
}
