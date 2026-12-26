import 'dart:math';

import 'package:flutter/material.dart';

import 'audio.dart';
import 'exercise.dart';
import 'lesson.dart';
import 'progress.dart';
import 'store.dart';
import 'theme.dart';
import 'widgets.dart';

enum Mode {
  guided('Séance guidée', '', Icons.route, Kind.values),
  reading('Lecture', 'Le sens des mots, seuls puis dans une phrase', Icons.menu_book_outlined, [
    Kind.meaning,
    Kind.cloze,
  ], Skill.reading),
  listening('Écoute', 'Des mots, puis des phrases à reconstituer', Icons.hearing, [
    Kind.listen,
    Kind.build,
  ], Skill.listening),
  tones('Tons', 'Retrouver les bons tons d’un mot', Icons.graphic_eq, [Kind.tones], Skill.tones),
  writing('Écriture', 'Retrouver un mot, puis l’écrire au clavier', Icons.edit_outlined, [
    Kind.recall,
    Kind.write,
  ], Skill.writing),
  weak('Points faibles', 'Vos erreurs récentes et mots difficiles', Icons.healing_outlined, [
    Kind.meaning,
    Kind.listen,
    Kind.recall,
    Kind.cloze,
  ]);

  const Mode(this.title, this.subtitle, this.icon, this.kinds, [this.skill]);
  final String title, subtitle;
  final IconData icon;
  final List<Kind> kinds;
  final Skill? skill;

  static Mode of(Skill s) => values.firstWhere((m) => m.skill == s);
}

/// Words a quiz may ask about: only learned ones, never the rest of the deck.
List<Word> _targets(Mode mode) => mode == Mode.weak
    ? {
        ...store.mistakes.map(store.byKey).whereType<Word>().where((w) => !w.isNew && w.lang == store.course.id),
        ...store.learned.where((w) => w.weak),
      }.toList()
    : store.learned.toList();

const minLearned = 4;

/// The words of a guided session, as fluent plans them: two well-known ones to warm up, then what's due,
/// what's hard and what's freshest.
({List<Word> warmUp, List<Word> main}) guidedWords(Random rng) {
  final due = store.due.toSet();
  final strong = store.learned.where((w) => !w.weak && !due.contains(w)).toList()
    ..sort((a, b) => b.interval.compareTo(a.interval));
  final warmUp = store.learned.length < 8 ? <Word>[] : ((strong.take(10).toList()..shuffle(rng)).take(2).toList());
  final fresh = store.learned.toList()..sort((a, b) => a.interval.compareTo(b.interval));
  final main = <Word>{...due.take(8), ..._targets(Mode.weak), ...fresh}..removeAll(warmUp);
  return (warmUp: warmUp, main: main.take(10).toList());
}

/// The "Pratiquer" tab.
class PracticeTab extends StatelessWidget {
  const PracticeTab({super.key});

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final learned = store.learned.length;
    if (learned < minLearned) {
      final next = store.nextLesson;
      return EmptyState(
        icon: Icons.quiz_outlined,
        title: 'Apprenez d’abord quelques mots',
        message:
            'Les quiz portent uniquement sur les mots vus en leçon. '
            'Encore ${minLearned - learned} mot${minLearned - learned > 1 ? 's' : ''} et c’est parti !',
        actions: [
          if (next != null)
            FilledButton.icon(
              onPressed: () => LessonPage.open(context, next),
              icon: const Icon(Icons.play_arrow_rounded),
              label: const Text('Continuer le cours'),
            ),
        ],
      );
    }
    final weak = _targets(Mode.weak).length;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
      children: [
        Card(
          color: cs.primaryContainer,
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  Mode.guided.title,
                  style: tt.titleLarge?.copyWith(color: cs.onPrimaryContainer, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 4),
                Text(
                  'Un échauffement, puis vos révisions et vos points faibles. La difficulté suit vos réponses.',
                  style: tt.bodyMedium?.copyWith(color: cs.onPrimaryContainer),
                ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                  onPressed: () => QuizSession.open(context, Mode.guided),
                  icon: const Icon(Icons.play_arrow_rounded),
                  label: const Text('Commencer · 5 min'),
                ),
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(4, 24, 0, 4),
          child: Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text('Par compétence', style: tt.titleMedium),
              TextButton(onPressed: () => ProgressPage.open(context), child: const Text('Mes progrès')),
            ],
          ),
        ),
        Card(
          clipBehavior: Clip.antiAlias,
          child: Column(
            children: [
              for (final s in store.skills)
                ListTile(
                  onTap: () => QuizSession.open(context, Mode.of(s)),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
                  leading: Icon(Mode.of(s).icon, color: cs.primary),
                  title: Text(s.label, style: const TextStyle(fontWeight: FontWeight.w600)),
                  subtitle: Text(Mode.of(s).subtitle),
                  trailing: SkillLevel(store.skillLevel(s)),
                ),
              const Divider(height: 1, indent: 60, endIndent: 20),
              ListTile(
                enabled: weak > 0,
                onTap: () => QuizSession.open(context, Mode.weak),
                contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 4),
                leading: Icon(Mode.weak.icon, color: weak > 0 ? cs.primary : null),
                title: Text(Mode.weak.title, style: const TextStyle(fontWeight: FontWeight.w600)),
                subtitle: Text(weak > 0 ? Mode.weak.subtitle : 'Aucun mot difficile pour l’instant, bravo !'),
                trailing: weak > 0 ? Text('$weak', style: tt.titleMedium) : null,
              ),
            ],
          ),
        ),
      ],
    );
  }
}

/// About ten questions, made one at a time so that they follow the learner: harder kinds after four answers
/// mostly right, easier ones after four mostly wrong (fluent's 50 % and 70 %). A missed word comes back once,
/// at the end.
class QuizSession extends StatefulWidget {
  const QuizSession(this.mode, {super.key});
  final Mode mode;

  static Future<void> open(BuildContext context, Mode mode) =>
      Navigator.push(context, MaterialPageRoute(builder: (_) => QuizSession(mode)));

  @override
  State<QuizSession> createState() => _QuizSessionState();
}

class _QuizSessionState extends State<QuizSession> {
  final rng = Random();
  late List<Word> queue, pool;
  late Set<Word> warmUp, due;
  late int total;
  final missed = <Word>[];
  final latest = <bool>[]; // answers since the difficulty last changed
  Exercise? ex;
  int i = 0, score = 0, reviewed = 0, difficulty = 1;

  @override
  void initState() {
    super.initState();
    restart();
  }

  void restart() {
    if (widget.mode == Mode.guided) {
      final plan = guidedWords(rng);
      warmUp = plan.warmUp.toSet();
      queue = [...plan.warmUp, ...plan.main..shuffle(rng)];
    } else {
      warmUp = {};
      queue = _pick(_targets(widget.mode));
    }
    due = widget.mode == Mode.guided ? store.due.toSet() : {};
    pool = distractorPool(queue);
    total = queue.length;
    i = score = reviewed = 0;
    difficulty = 1;
    missed.clear();
    latest.clear();
    _next();
  }

  /// Ten words; weak ones (lapses, recent mistakes, short intervals) come up more.
  List<Word> _pick(List<Word> left) {
    double weight(Word w) =>
        1 + 2 * w.lapses + (store.mistakes.contains(w.key) ? 3 : 0) + (w.interval < 3 ? 1 : 0) + (w.ease < 2.3 ? 1 : 0);
    final picked = <Word>[];
    while (picked.length < 10 && left.isNotEmpty) {
      var r = rng.nextDouble() * left.fold(0.0, (s, w) => s + weight(w));
      final w = left.firstWhere((w) => (r -= weight(w)) <= 0, orElse: () => left.last);
      picked.add(w);
      left.remove(w);
    }
    return picked;
  }

  /// The next question, or none left.
  void _next() {
    final before = ex?.kind;
    ex = null;
    while (ex == null && i < queue.length) {
      ex = _exercise(queue[i], before);
      if (ex == null) {
        queue.removeAt(i);
        total--;
      }
    }
  }

  /// As hard as the learner can take, not twice the same kind if it can be avoided, the weakest skill first.
  /// A due word is only asked in ways that need recalling it: the answer counts as its review.
  Exercise? _exercise(Word w, Kind? before) {
    final level = warmUp.contains(w) ? 0 : difficulty;
    var kinds = due.contains(w) ? const [Kind.recall, Kind.cloze, Kind.write] : widget.mode.kinds;
    final easiest = kinds.map((k) => k.difficulty).reduce(min);
    final weakest = store.weakestSkill;
    final rank = {
      for (final k in kinds)
        if (k.difficulty <= max(level, easiest))
          k: k.difficulty - (k == before ? 1.5 : 0) + (k.skill == weakest ? .5 : 0) + rng.nextDouble(),
    };
    kinds = rank.keys.toList()..sort((a, b) => rank[b]!.compareTo(rank[a]!));
    for (final k in [...kinds, Kind.meaning]) {
      if (makeExercise(w, k, pool, rng) case final ex?) return ex;
    }
    return null;
  }

  void _answered(Word w, bool ok) {
    if (i < total) {
      ok ? score++ : missed.add(w);
      if (!ok) queue.add(w);
    }
    if (!warmUp.contains(w)) {
      latest.add(ok);
      final right = latest.where((r) => r).length / latest.length;
      if (latest.length >= 4 && (right < .5 || right > .7)) {
        difficulty = (difficulty + (right > .7 ? 1 : -1)).clamp(0, 2);
        latest.clear();
      }
    }
    if (due.contains(w)) {
      store.grade(w, ok ? Grade.good : Grade.again);
      if (ok) {
        due.remove(w);
        reviewed++;
      }
    }
    store.quizAnswer(w, ok);
  }

  @override
  Widget build(BuildContext context) {
    final q = ex;
    if (q == null) return _results(context);
    return Scaffold(
      appBar: SessionBar(
        progress: i / queue.length,
        trailing: Center(child: Text('${i + 1}/${queue.length}', style: Theme.of(context).textTheme.labelLarge)),
      ),
      body: KeyedSubtree(
        key: ValueKey(i),
        child: ExerciseView(
          exercise: q,
          onAnswer: (ok) => _answered(q.word, ok),
          onDone: (_) {
            stopSpeech();
            setState(() {
              i++;
              _next();
            });
          },
        ),
      ),
    );
  }

  Widget _results(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final pct = total == 0 ? 0 : score / total;
    final palette = context.palette;
    return Scaffold(
      appBar: AppBar(),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
        children: [
          Center(
            child: ProgressRing(
              value: pct.toDouble(),
              size: 120,
              stroke: 10,
              child: Text('$score/$total', style: tt.headlineMedium?.copyWith(fontWeight: FontWeight.w700)),
            ),
          ),
          const SizedBox(height: 20),
          Text(
            pct >= .8
                ? 'Excellent ! ${store.course.bravo}'
                : pct >= .5
                ? 'Pas mal, continuez !'
                : 'On révise et on recommence !',
            textAlign: TextAlign.center,
            style: tt.headlineSmall,
          ),
          if (reviewed > 0) ...[
            const SizedBox(height: 8),
            Text(
              reviewed > 1 ? '$reviewed révisions faites au passage' : 'Une révision faite au passage',
              textAlign: TextAlign.center,
              style: tt.bodyLarge?.copyWith(color: cs.onSurfaceVariant),
            ),
          ],
          if (missed.isNotEmpty) ...[
            const SizedBox(height: 24),
            Text('À revoir', style: tt.titleMedium),
            const SizedBox(height: 8),
            Card(
              child: Column(
                children: [
                  for (final w in missed)
                    ListTile(
                      onTap: () => play(w),
                      leading: Text(w.hanzi, style: script(24, weight: FontWeight.w600)),
                      title: Text(w.fr, maxLines: 1, overflow: TextOverflow.ellipsis),
                      subtitle: Text(pronLine(w), style: script(13, color: cs.onSurfaceVariant)),
                      trailing: Icon(Icons.volume_up_outlined, color: palette.warning.color),
                    ),
                ],
              ),
            ),
          ],
          const SizedBox(height: 24),
          Card(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: Column(
                children: [
                  for (final s in widget.mode.skill == null ? store.skills : [widget.mode.skill!]) SkillTile(s),
                ],
              ),
            ),
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        minimum: const EdgeInsets.fromLTRB(16, 8, 16, 16),
        child: Row(
          spacing: 12,
          children: [
            Expanded(
              child: OutlinedButton(
                style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                onPressed: () => setState(restart),
                child: const Text('Rejouer'),
              ),
            ),
            Expanded(
              child: FilledButton(
                style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
                onPressed: () => Navigator.pop(context),
                child: const Text('Terminer'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
