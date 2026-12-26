import 'package:flutter/material.dart';

import 'details.dart';
import 'quiz.dart';
import 'store.dart';
import 'widgets.dart';

/// A level from 1 to 5, or none yet.
class SkillLevel extends StatelessWidget {
  const SkillLevel(this.level, {super.key});
  final int level;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Semantics(
      label: level == 0 ? 'Niveau pas encore évalué' : 'Niveau $level sur 5',
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (var i = 1; i <= 5; i++)
            Container(
              width: 8,
              height: 16,
              margin: const EdgeInsets.only(left: 3),
              decoration: BoxDecoration(
                color: i <= level ? cs.primary : cs.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(3),
              ),
            ),
        ],
      ),
    );
  }
}

/// A skill with its level and what it rests on; a tap practises it.
class SkillTile extends StatelessWidget {
  const SkillTile(this.skill, {super.key, this.onTap});
  final Skill skill;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final (:accuracy, :answers) = store.skill(skill);
    return ListTile(
      onTap: onTap,
      leading: Icon(Mode.of(skill).icon, color: Theme.of(context).colorScheme.primary),
      title: Text(skill.label, style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: Text(
        store.skillLevel(skill) == 0
            ? 'Encore ${5 - answers} réponse${answers < 4 ? 's' : ''} pour l’évaluer'
            : '${(accuracy * 100).round()} % de réussite récente',
      ),
      trailing: SkillLevel(store.skillLevel(skill)),
    );
  }
}

/// How the learner is doing in the current course: words, skills, the week, what to work on.
class ProgressPage extends StatelessWidget {
  const ProgressPage({super.key});

  static Future<void> open(BuildContext context) =>
      Navigator.push(context, MaterialPageRoute(builder: (_) => const ProgressPage()));

  static const _steps = [10, 25, 50, 100, 250, 500, 1000, 2000, 4000, 7000, 10000];

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Mes progrès')),
    body: ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final cs = Theme.of(context).colorScheme;
        final tt = Theme.of(context).textTheme;
        final muted = tt.bodyMedium?.copyWith(color: cs.onSurfaceVariant);
        final learned = store.learned.length, mastered = store.learned.where((w) => w.mastered).length;
        final goal = _steps.firstWhere((s) => s > learned, orElse: () => learned);
        final week = [for (var ago = 6; ago >= 0; ago--) store.answers(ago)];
        double? rate(Iterable<({int right, int total})> days) {
          final total = days.fold(0, (n, d) => n + d.total);
          return total == 0 ? null : days.fold(0, (n, d) => n + d.right) / total;
        }

        final now = rate(week), before = rate([for (var ago = 13; ago >= 7; ago--) store.answers(ago)]);
        final gain = now == null || before == null ? null : ((now - before) * 100).round();
        final weak = (store.learned.where((w) => w.weak).toList()..sort((a, b) => b.lapses.compareTo(a.lapses))).take(
          8,
        );
        final focus = store.weakestSkill;
        Widget heading(String text) => Padding(
          padding: const EdgeInsets.fromLTRB(4, 28, 4, 12),
          child: Text(text, style: tt.titleMedium),
        );
        return ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          children: [
            Card(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('$learned mot${learned > 1 ? 's' : ''} appris', style: tt.headlineSmall),
                    Text(
                      'dont $mastered maîtrisé${mastered > 1 ? 's' : ''} · série de ${store.streak} '
                      'jour${store.streak > 1 ? 's' : ''}',
                      style: muted,
                    ),
                    const SizedBox(height: 16),
                    LinearProgressIndicator(
                      value: goal == 0 ? 0 : learned / goal,
                      minHeight: 8,
                      borderRadius: BorderRadius.circular(8),
                      semanticsLabel: 'Prochain palier',
                    ),
                    const SizedBox(height: 8),
                    Text(
                      goal > learned
                          ? 'Prochain palier : $goal mots, encore ${goal - learned}'
                          : 'Tout le cours est appris',
                      style: muted,
                    ),
                  ],
                ),
              ),
            ),
            heading('Compétences'),
            Card(
              clipBehavior: Clip.antiAlias,
              child: Column(
                children: [
                  for (final s in store.skills)
                    SkillTile(s, onTap: learned < minLearned ? null : () => QuizSession.open(context, Mode.of(s))),
                ],
              ),
            ),
            if (learned >= minLearned) ...[
              const SizedBox(height: 12),
              FilledButton.tonalIcon(
                onPressed: () => QuizSession.open(context, Mode.of(focus)),
                icon: Icon(Mode.of(focus).icon),
                label: Text('À travailler en priorité : ${focus.label.toLowerCase()}', textAlign: TextAlign.center),
              ),
            ],
            heading('Réponses des 7 derniers jours'),
            Card(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 20, 16, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    DayBars([for (final d in week) d.total], firstDay: -6),
                    const SizedBox(height: 12),
                    Text(
                      now == null
                          ? 'Aucun exercice cette semaine.'
                          : '${(now * 100).round()} % de bonnes réponses'
                                '${gain == null || gain == 0 ? '' : ', ${gain.abs()} point${gain.abs() > 1 ? 's' : ''} de '
                                          '${gain > 0 ? 'plus' : 'moins'} que la semaine précédente'}.',
                      style: muted,
                    ),
                  ],
                ),
              ),
            ),
            if (weak.isNotEmpty) ...[
              heading('Mots difficiles'),
              Wrap(
                spacing: 8,
                children: [
                  for (final w in weak)
                    ActionChip(
                      label: Text('${w.hanzi}  ${w.fr.split(' ;').first}', style: script(15)),
                      onPressed: () => showWordSheet(context, w),
                    ),
                ],
              ),
            ],
          ],
        );
      },
    ),
  );
}
