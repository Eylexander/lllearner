import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import 'chat.dart';
import 'correction.dart';
import 'course_local.dart' show friend;
import 'fiche.dart';
import 'local.dart';
import 'packs.dart';
import 'store.dart';
import 'talk.dart';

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
- À chacune de mes réponses : ce qui est réussi, une note sur 10, les erreurs (grave, moyenne ou mineure) expliquées en une phrase, puis la version correcte. Après une erreur grave, fais-la-moi recopier avant de continuer.
- Adapte la difficulté toutes les 3 ou 4 réponses : plus simple sous 50 % de réussite, plus dur au-dessus de 70 %.
- Quand tu repères une erreur récurrente ou révélatrice (ton, ordre des mots, particule, mot mal choisi…), termine ta réponse par un bloc de code JSON [{"erreur": "description courte et précise, en français, avec un exemple"}] (dans le même tableau que les nouveaux mots s'il y en a), pour que mon application la garde en mémoire. Ne renvoie pas une erreur déjà listée dans mon profil.''';

String _profile() {
  final c = store.course;
  final seen = store.learned.toList();
  final hard = (seen.where((w) => w.weak).toList()..sort((a, b) => b.lapses.compareTo(a.lapses))).take(12);
  final recent = store.mistakes.map(store.byKey).whereType<Word>().take(10);
  String fmt(Word w) => '${w.hanzi} (${w.roman}, « ${w.fr} »)';
  final next = store.nextLesson;
  final levels = [
    for (final s in store.skills)
      if (store.skillLevel(s) > 0)
        '${s.label.toLowerCase()} ${store.skillLevel(s)}/5 (${(store.skill(s).accuracy * 100).round()} %)',
  ].join(', ');
  return '''Mon profil d'apprenant :
- Francophone, j'apprends ${c.claude}. Réponds-moi en français.
${store.about.trim().isEmpty ? '' : '- À propos de moi (adapte tes exemples, thèmes et mots à ça) : ${store.about.trim()}\n'}- Mots appris : ${seen.length}/${store.words.length}, dont ${seen.where((w) => w.mastered).length} maîtrisés. Série : ${store.streak} jour(s).
- Où j'en suis dans le cours : ${next == null ? 'tout vu' : '${next.unit.section}, ${next.unit.name}'}.
- Derniers mots appris : ${seen.reversed.take(12).map((w) => w.hanzi).join('、')}.
- Mots difficiles : ${hard.isEmpty ? "aucun pour l'instant" : hard.map(fmt).join(', ')}.
- Erreurs récentes : ${recent.isEmpty ? 'aucune' : recent.map(fmt).join(', ')}.
${levels.isEmpty ? '' : '- Compétences, d’après mes exercices : $levels.\n'}- Erreurs récurrentes notées lors de nos séances : ${store.patterns.isEmpty ? 'aucune pour l’instant' : store.patterns.join(' ; ')}.''';
}

enum Assistant { claudeApp, claudeApi, local }

Assistant get _claude => store.apiKey.isEmpty ? Assistant.claudeApp : Assistant.claudeApi;

/// The one that answers: with a local model, the learner's choice, or the model until they choose if
/// there's no API key.
Assistant get assistant =>
    packs.model != null && (store.preferLocal ?? store.apiKey.isEmpty) ? Assistant.local : _claude;

/// Opens a page that uses the local model.
void _openLocal(Widget Function(LocalModel model) page, {bool replace = false}) {
  final model = LocalModel(packs.model!);
  FocusManager.instance.primaryFocus?.unfocus(); // or the keyboard comes back with this page
  final route = MaterialPageRoute(builder: (_) => page(model));
  replace ? navigator.currentState?.pushReplacement(route) : navigator.currentState?.push(route);
}

/// The local model's explanation of a word, under what the dictionary says of it.
void explainWord(Word w) => _openLocal(
  (model) => ChatPage(
    '', // explain() asks
    title: 'Expliquer ce mot',
    ask: (_) => model.explain(w),
    close: model.close,
    local: true,
    header: WordCard(w, brief: true),
  ),
);

/// A spoken conversation with the local model, from a fixed first line; [label]: a key of Course.scenarios.
void talkScene(String label) {
  final scene = store.course.local.scenes[label]!;
  _openLocal(
    (model) => TalkPage(
      title: label,
      role: scene.role,
      opening: scene.opening,
      ask: (messages) => model.talk(scene, messages, about: label == friend ? store.about.trim() : ''),
      hear: model.hear,
      prepare: model.prepare,
      write: () => playScene(label),
      close: model.close,
    ),
  );
}

/// The same scene, written: instead of [talkScene].
void playScene(String label) {
  final scene = store.course.local.scenes[label]!;
  _openLocal(
    (model) => ChatPage(
      '(La scène commence.)',
      title: label,
      ask: (messages) => model.play(scene, messages),
      hear: model.hear,
      close: model.close,
      local: true,
      opening: scene.opening,
    ),
    replace: true,
  );
}

/// Opens Claude with [task] and the learner's profile: in the app with an API key, else in the Claude app.
Future<void> askClaude(String task) async {
  final prompt = '${_profile()}\n\n$_rules\n\n$task';
  FocusManager.instance.primaryFocus?.unfocus();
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
    final activities = _Activities([
      (
        icon: Icons.auto_stories,
        title: 'Leçon sur mesure',
        subtitle: 'Vos mots difficiles en contexte, et 8 nouveaux mots à importer',
        onTap: () => askClaude(
          'Crée-moi une leçon de 15 minutes adaptée à ce profil : réutilise mes mots difficiles dans des phrases, '
          'introduis 8 nouveaux mots utiles au quotidien, puis un court dialogue avec ${c.romanization} et '
          'traduction, et enfin 3 petits exercices. $_deckFormat',
        ),
      ),
      (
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
      (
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
      (
        icon: Icons.menu_book,
        title: 'Lecture',
        subtitle: 'Un court texte avec les mots que vous connaissez, puis des questions',
        onTap: () => askClaude(
          'Fais-moi une séance de lecture. Écris un court texte (6 à 8 phrases) d’un genre varié (message, annonce, '
          'histoire, petit article…), presque uniquement avec mes mots appris et des mots plus simples, en '
          '${c.writing} seulement, sans ${c.romanization} ni traduction, puis attends que je te dise « prêt ». '
          'Pose-moi ensuite 5 questions, une par une : l’idée principale, un détail, un mot en contexte, une '
          'déduction, un vrai ou faux. Après chaque réponse, cite le passage du texte qui la justifie. À la fin, '
          'donne le texte complet avec ${c.romanization} et traduction, puis ses mots nouveaux. $_deckFormat',
        ),
      ),
      (
        icon: Icons.edit_note,
        title: 'Rédaction',
        subtitle: 'Un message à écrire, corrigé et noté en détail',
        onTap: () => askClaude(
          'Fais-moi une séance d’écriture. Propose une seule situation de la vie courante ${c.region}, adaptée à mon '
          'niveau (message à un ami, demande à un commerçant, annonce, petit mail poli…), avec la longueur attendue, '
          'ce que je dois y mettre et le ton (familier ou poli). Attends mon texte entier sans m’aider, puis '
          'corrige-le : ce qui est réussi, les erreurs par gravité avec leur explication, le texte corrigé en '
          '${c.writing} et en ${c.romanization}, et une note sur 10 pour la grammaire, le vocabulaire, '
          'l’organisation et la clarté. Sous 7 sur 10, propose-moi de le réécrire.',
        ),
      ),
    ]);

    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      children: [
        if (model != null) ...[
          SegmentedButton(
            segments: const [
              ButtonSegment(value: false, label: Text('Claude')),
              ButtonSegment(value: true, label: Text('Hors ligne')),
            ],
            selected: {local},
            onSelectionChanged: (s) => store.set(() => store.preferLocal = s.single),
          ),
          const SizedBox(height: 12),
        ],
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Text(switch (assistant) {
            Assistant.claudeApp =>
              'Chaque activité s’ouvre dans l’app Claude, avec un message adapté à votre profil. Pour ajouter les mots '
                  'qu’elle propose, partagez sa réponse vers LLLearner.',
            Assistant.claudeApi =>
              'L’assistant répond ici, à partir de votre profil. Les nouveaux mots qu’il propose deviennent vos '
                  'prochaines leçons.',
            Assistant.local => 'L’assistant répond sur le téléphone, sans Internet. Il est moins sûr que Claude.',
          }, style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant)),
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
        if (!local) ...[activities, const SizedBox(height: 12)],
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
                    Expanded(child: Text('Conversation', style: tt.titleMedium)),
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  local
                      ? 'Parlez à voix haute avec un personnage qui vous pose des questions, sans corrections'
                      : 'Jeu de rôle, avec corrections à chaque réplique',
                  style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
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
                            ? talkScene(label)
                            : askClaude(
                                'Jouons une conversation $where. Tu joues mon interlocuteur, moi l’apprenant. Règles : une '
                                'seule réplique à la fois, simple et adaptée à mon niveau (réutilise mes mots), avec '
                                '${c.romanization} et la traduction française entre parenthèses. Après chacune de mes '
                                'réponses, corrige brièvement mes erreurs (${c.hasTones ? 'tons, ' : ''}grammaire, tournure '
                                'plus naturelle), en regardant d’abord si le message passe : ne relève que ce qui gêne la compréhension ou '
                                'revient souvent, et propose une façon plus naturelle de le dire, avant '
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
                    Expanded(child: Text('Corriger ma phrase', style: tt.titleMedium)),
                  ],
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: sentence,
                  style: script(18),
                  decoration: InputDecoration(
                    hintText: local ? c.sentenceHint.split(' / ').first : c.sentenceHint, // reads no romanization
                    border: const OutlineInputBorder(),
                  ),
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
                  icon: Icon(local ? Icons.spellcheck : Icons.send),
                  label: Text(local ? 'Vérifier' : 'Envoyer à l’assistant'),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        if (packs.offered case final p?) ...[
          Card(
            clipBehavior: Clip.antiAlias,
            child: ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
              leading: Icon(Icons.download_for_offline_outlined, color: cs.primary),
              title: Text(p.title, style: const TextStyle(fontWeight: FontWeight.w600)),
              subtitle: Text(
                'Converser et vérifier vos phrases sans Internet. À télécharger : ${formatBytes(p.bytes)}',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const PacksPage())),
            ),
          ),
          const SizedBox(height: 12),
        ],
        if (local) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 16, 4, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Avec Claude', style: tt.titleMedium),
                const SizedBox(height: 4),
                Text(
                  'Trop difficiles pour l’assistant hors ligne : elles s’ouvrent dans Claude.',
                  style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
                ),
              ],
            ),
          ),
          activities,
          const SizedBox(height: 12),
        ],
        const SizedBox(height: 12),
        TextFormField(
          initialValue: store.about,
          minLines: 2,
          maxLines: 5,
          decoration: const InputDecoration(
            labelText: 'À propos de moi',
            hintText: 'Pourquoi vous apprenez, vos centres d’intérêt, votre métier, un voyage prévu…',
            helperText: 'Pour des leçons et des exemples qui vous ressemblent',
            helperMaxLines: 2,
            border: OutlineInputBorder(),
          ),
          onChanged: store.setAbout,
          onTapOutside: (_) => FocusScope.of(context).unfocus(),
        ),
        const SizedBox(height: 16),
        Card(
          clipBehavior: Clip.antiAlias,
          child: ExpansionTile(
            shape: const Border(),
            collapsedShape: const Border(),
            tilePadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
            childrenPadding: const EdgeInsets.fromLTRB(20, 0, 20, 20),
            expandedCrossAxisAlignment: CrossAxisAlignment.start,
            leading: const Icon(Icons.playlist_add),
            title: const Text('Importer des mots', style: TextStyle(fontWeight: FontWeight.w600)),
            subtitle: Text('Depuis une réponse de Claude', style: TextStyle(color: cs.onSurfaceVariant)),
            children: [
              Text(
                'Le plus simple : dans l’app Claude, partagez la réponse vers LLLearner. Sinon, collez-la ici. Les mots '
                'importés deviennent vos prochaines leçons.',
                style: tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: deck,
                minLines: 3,
                maxLines: 6,
                decoration: InputDecoration(
                  hintText: 'La réponse entière, avec sa liste de mots',
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    tooltip: 'Coller',
                    icon: const Icon(Icons.content_paste),
                    onPressed: () async => deck.text = (await Clipboard.getData('text/plain'))?.text ?? '',
                  ),
                ),
              ),
              const SizedBox(height: 12),
              FilledButton.tonalIcon(onPressed: import, icon: const Icon(Icons.add), label: const Text('Importer')),
            ],
          ),
        ),
      ],
    );
  }
}

typedef _Activity = ({IconData icon, String title, String subtitle, VoidCallback onTap});

/// What only Claude does well enough.
class _Activities extends StatelessWidget {
  const _Activities(this.all);
  final List<_Activity> all;

  @override
  Widget build(BuildContext context) => Card(
    clipBehavior: Clip.antiAlias,
    child: Column(
      children: [
        for (final (i, a) in all.indexed) ...[
          if (i > 0) const Divider(height: 1, indent: 60, endIndent: 20),
          ListTile(
            onTap: a.onTap,
            contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
            leading: Icon(a.icon, color: Theme.of(context).colorScheme.primary),
            title: Text(a.title, style: const TextStyle(fontWeight: FontWeight.w600)),
            subtitle: Text(a.subtitle),
            trailing: Icon(_claude == Assistant.claudeApp ? Icons.open_in_new : Icons.chevron_right, size: 20),
          ),
        ],
      ],
    ),
  );
}
