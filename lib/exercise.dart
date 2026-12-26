import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'audio.dart';
import 'pinyin.dart';
import 'store.dart';
import 'theme.dart';
import 'widgets.dart';

/// meaning: characters → French; recall: French → characters; listen: audio → French;
/// tones: characters and audio → the pinyin with the right tones; cloze: a sentence and its French → the
/// missing word; write: French → the word, typed; build: a sentence heard → its words in order.
enum Kind {
  meaning(Skill.reading, 0),
  listen(Skill.listening, 0),
  recall(Skill.writing, 1),
  tones(Skill.tones, 1),
  cloze(Skill.reading, 1),
  write(Skill.writing, 2),
  build(Skill.listening, 2);

  const Kind(this.skill, this.difficulty);
  final Skill skill;
  final int difficulty; // 0 to 2
}

class Option {
  const Option(this.text, {this.word, this.correct = false});
  final String text;
  final Word? word; // the word this option stands for (revealed after answering)
  final bool correct;
}

class Exercise {
  Exercise(this.word, this.kind, this.options, {this.sentence});
  final Word word;
  final Kind kind;
  final List<Option> options; // build: the tiles, a few of them useless; write: none
  final Example? sentence; // cloze, build
}

final _text = RegExp(r'[\p{L}\p{N}]', unicode: true);

/// A sentence's words without punctuation, to put back in order: the deck's, or what spaces separate.
List<String> tiles(String sentence) => [
  for (final t in store.course.hasCharacters ? store.segment(sentence).map((s) => s.$1) : sentence.split(' '))
    if (t.replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), '') case final s when s.contains(_text)) s,
];

/// The word that what was typed stands for, or null if it's wrong: [w] in characters, romanized (without
/// tones: they have their own exercise) or in zhuyin, or another word of [deck] with one of its French senses.
Word? typedWord(Word w, String typed, Iterable<Word> deck) {
  String clean(String s) => s.replaceAll(RegExp(r'[^\p{L}]|[ˊˇˋ]', unicode: true), '');
  final said = clean(typed), sound = plain(said).replaceAll('v', 'u'); // nv, as keyboards write nü
  if (said.isEmpty) return null;
  bool same(Word o) => clean(o.hanzi) == said || clean(o.sound) == sound || clean(o.zhuyin) == said;
  Set<String> senses(Word o) =>
      {for (final s in o.fr.split(';')) plain(s.replaceAll(RegExp(r'\(.*?\)'), '').trim())}..remove('');
  if (same(w)) return w;
  final mine = senses(w);
  return deck.where((o) => same(o) && senses(o).any(mine.contains)).firstOrNull;
}

/// Words to draw wrong answers from: the given ones, words already learned, and the
/// words next to [targets] in the course (same level) — never the whole deck, so a
/// beginner isn't shown advanced vocabulary.
List<Word> distractorPool(Iterable<Word> targets, {Iterable<Word> also = const []}) {
  final words = store.words;
  final index = {for (final (i, w) in words.indexed) w.key: i};
  return {
    ...also,
    ...store.learned,
    for (final t in targets)
      if (index[t.key] case final i?) ...words.sublist(max(0, i - 30), min(words.length, i + 30)),
  }.toList();
}

/// An exercise of [kind] on [w] with three wrong options from [pool], or null when the
/// pool can't provide three clearly different ones (or the word has no tone to ask).
Exercise? makeExercise(Word w, Kind kind, List<Word> pool, Random rng, {Set<Word> familiar = const {}}) {
  if (kind == Kind.tones) {
    if (!store.course.hasTones) return null;
    final wrong = toneVariants(w.roman, 3, rng);
    if (wrong.length < 3) return null;
    return Exercise(w, kind, [Option(w.roman, word: w, correct: true), for (final r in wrong) Option(r)]..shuffle(rng));
  }
  if (kind == Kind.write) return w.hanzi.length > 8 ? null : Exercise(w, kind, const []);
  if (kind == Kind.build) {
    final e = (store.examples(w).toList()..shuffle(rng))
        .where((e) => tiles(e.hanzi).length >= 3 && tiles(e.hanzi).length <= 8)
        .firstOrNull;
    if (e == null) return null;
    final extra = pool.where((o) => !e.hanzi.contains(o.hanzi) && o.hanzi.length <= 4).toList()..shuffle(rng);
    return Exercise(
      w,
      kind,
      [for (final t in tiles(e.hanzi)) Option(t), for (final o in extra.take(2)) Option(o.hanzi)]..shuffle(rng),
      sentence: e,
    );
  }
  final sentence = kind != Kind.cloze
      ? null
      // Where it stands as a word of its own, not inside another one.
      : (store.examples(w).toList()..shuffle(rng)).where((e) {
          final words = store.segment(e.hanzi);
          final alone = words.where((s) => s.$1 == w.hanzi).length;
          return words.length > 2 && alone > 0 && e.hanzi.split(w.hanzi).length == alone + 1;
        }).firstOrNull;
  if (kind == Kind.cloze && sentence == null) return null;
  final others =
      pool
          .where(
            (o) =>
                o.lang == w.lang &&
                o.hanzi != w.hanzi &&
                o.sound != w.sound &&
                o.core != w.core &&
                !o.fr.contains(w.fr) &&
                !w.fr.contains(o.fr) &&
                !(sentence?.hanzi.contains(o.hanzi) ?? false),
          )
          .toList()
        ..shuffle(rng);
  // Look-alikes, so no option can be ruled out without knowing the word: words already seen
  // (learned, or in [familiar], e.g. the lesson's) rather than strangers, as many characters
  // as the answer, sharing one of its characters, same theme.
  int rank(Word o) =>
      (!o.isNew || familiar.contains(o) ? 0 : 6) +
      (o.hanzi.length == w.hanzi.length ? 0 : 3) +
      (o.tag == w.tag ? 0 : 1) -
      (o.hanzi.split('').any(w.hanzi.contains) ? 1 : 0);
  final ranked = [for (final o in others) (rank(o), o)]..sort((a, b) => a.$1.compareTo(b.$1));
  final picked = <Word>[];
  for (final (_, o) in ranked) {
    if (picked.length == 3) break;
    if (picked.any((p) => p.hanzi == o.hanzi || p.core == o.core)) continue;
    picked.add(o);
  }
  if (picked.length < 3) return null;
  String label(Word o) => kind == Kind.recall || kind == Kind.cloze ? o.hanzi : o.fr;
  return Exercise(
    w,
    kind,
    [Option(label(w), word: w, correct: true), for (final o in picked) Option(label(o), word: o)]..shuffle(rng),
    sentence: sentence,
  );
}

/// One question; after an answer, a feedback panel with the right
/// word and a Continue button that calls [onDone] with whether it was right.
class ExerciseView extends StatefulWidget {
  const ExerciseView({super.key, required this.exercise, required this.onDone, this.onAnswer});
  final Exercise exercise;
  final ValueChanged<bool> onDone;
  final ValueChanged<bool>? onAnswer;

  @override
  State<ExerciseView> createState() => _ExerciseViewState();
}

class _ExerciseViewState extends State<ExerciseView> {
  /// "Je ne sais pas": a miss that shows the answer, instead of guessing.
  static const _dunno = Option('');
  Option? picked;
  bool? right; // null until answered
  Word? said; // write: the word typed, when it's another right one
  final typed = TextEditingController();
  final chosen = <Option>[]; // build: the tiles in the learner's order

  Exercise get ex => widget.exercise;
  bool get answered => right != null;

  @override
  void initState() {
    super.initState();
    if (ex.kind == Kind.listen || ex.kind == Kind.tones) play(ex.word);
    if (ex.kind == Kind.build) speak(ex.sentence!.hanzi);
  }

  @override
  void dispose() {
    typed.dispose();
    super.dispose();
  }

  void answer(Option o) {
    if (!answered) _end(o.correct, o);
  }

  void _checkTyped() {
    if (answered || typed.text.trim().isEmpty) return;
    said = typedWord(ex.word, typed.text, store.words);
    _end(said != null);
  }

  void _checkOrder() {
    if (!answered) _end(chosen.map((o) => o.text).join() == tiles(ex.sentence!.hanzi).join());
  }

  void _end(bool ok, [Option? o]) {
    ok ? HapticFeedback.lightImpact() : HapticFeedback.heavyImpact();
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      right = ok;
      picked = o;
    });
    if (ex.sentence case final e?) {
      speak(e.hanzi);
    } else if (ex.kind != Kind.listen && ex.kind != Kind.tones) {
      play(ex.word);
    }
    store.recordAnswer(ex.kind.skill, ok);
    widget.onAnswer?.call(ok);
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final w = ex.word;
    final hint = store.hints;
    final question = switch (ex.kind) {
      Kind.meaning => 'Que veut dire ce mot ?',
      Kind.recall => 'Comment dit-on…',
      Kind.listen => 'Écoutez : que veut dire ce mot ?',
      Kind.tones => 'Quels sont les bons tons ?',
      Kind.cloze => 'Quel mot manque ?',
      Kind.write => 'Écrivez en ${store.course.writing} ou en ${store.course.romanization}',
      Kind.build => 'Écoutez, puis reconstituez la phrase',
    };
    void listen({bool slow = false}) =>
        ex.kind == Kind.build ? speak(ex.sentence!.hanzi, slow: slow) : play(w, slow: slow);
    final listenButtons = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        IconButton.filled(
          iconSize: 40,
          padding: const EdgeInsets.all(18),
          tooltip: 'Écouter',
          onPressed: listen,
          icon: const Icon(Icons.volume_up_rounded),
        ),
        const SizedBox(width: 12),
        IconButton.filledTonal(
          tooltip: 'Écouter lentement',
          onPressed: () => listen(slow: true),
          icon: const Icon(Icons.slow_motion_video),
        ),
      ],
    );
    final prompt = switch (ex.kind) {
      Kind.meaning => Column(
        children: [
          FittedBox(child: Hanzi(w.hanzi, w.roman, size: 64, weight: FontWeight.w600)),
          if (hint) ...[const SizedBox(height: 4), Pronunciation(w, size: 20)],
        ],
      ),
      Kind.recall || Kind.write => Text('« ${w.fr} »', textAlign: TextAlign.center, style: tt.headlineSmall),
      Kind.cloze => Column(
        children: [
          Text.rich(
            TextSpan(
              style: script(26),
              children: [
                for (final (i, part) in ex.sentence!.hanzi.split(w.hanzi).indexed) ...[
                  if (i > 0)
                    TextSpan(
                      text: answered ? w.hanzi : ' ____ ',
                      semanticsLabel: answered ? null : ' mot manquant ',
                      style: TextStyle(color: cs.primary, fontWeight: FontWeight.w700),
                    ),
                  TextSpan(text: part),
                ],
              ],
            ),
            textAlign: TextAlign.center,
          ),
          const SizedBox(height: 12),
          Text(
            ex.sentence!.fr,
            textAlign: TextAlign.center,
            style: tt.bodyLarge?.copyWith(color: cs.onSurfaceVariant),
          ),
        ],
      ),
      Kind.listen || Kind.build => listenButtons,
      Kind.tones => Column(
        children: [
          FittedBox(child: Hanzi(w.hanzi, w.roman, size: 56, weight: FontWeight.w600, toneColors: false)),
          const SizedBox(height: 12),
          listenButtons,
        ],
      ),
    };

    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
            children: [
              Text(question, style: tt.titleMedium?.copyWith(color: cs.onSurfaceVariant)),
              const SizedBox(height: 16),
              Card(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 20),
                  child: Center(child: prompt),
                ),
              ),
              const SizedBox(height: 20),
              if (ex.kind == Kind.write) ...[
                TextField(
                  controller: typed,
                  autofocus: true,
                  enabled: !answered,
                  autocorrect: false,
                  textInputAction: TextInputAction.done,
                  style: script(24),
                  textAlign: TextAlign.center,
                  decoration: InputDecoration(border: const OutlineInputBorder(), helperText: hintFor(w)),
                  onSubmitted: (_) => _checkTyped(),
                ),
                const SizedBox(height: 16),
                if (!answered) _CheckButton(_checkTyped),
              ],
              if (ex.kind == Kind.build) ...[
                _Tiles(
                  options: ex.options,
                  chosen: chosen,
                  right: right,
                  onTap: (o) => setState(() => chosen.contains(o) ? chosen.remove(o) : chosen.add(o)),
                ),
                const SizedBox(height: 16),
                if (!answered) _CheckButton(chosen.isEmpty ? null : _checkOrder),
              ],
              if (ex.kind != Kind.build)
                for (final o in ex.options) ...[
                  _OptionTile(
                    option: o,
                    kind: ex.kind,
                    state: !answered
                        ? null
                        : o.correct
                        ? true
                        : o == picked
                        ? false
                        : null,
                    revealed: answered,
                    onTap: () => answer(o),
                  ),
                  const SizedBox(height: 10),
                ],
              if (!answered)
                Center(
                  child: TextButton.icon(
                    onPressed: () => answer(_dunno),
                    icon: const Icon(Icons.help_outline),
                    label: const Text('Je ne sais pas'),
                  ),
                ),
            ],
          ),
        ),
        AnimatedSize(
          duration: const Duration(milliseconds: 220),
          curve: Curves.easeOut,
          child: !answered
              ? const SizedBox(width: double.infinity)
              // Read out by screen readers as it appears.
              : Semantics(
                  container: true,
                  liveRegion: true,
                  child: _Feedback(ex, right!, widget.onDone, unknown: picked == _dunno, said: said),
                ),
        ),
      ],
    );
  }
}

/// How long the word to type is.
String hintFor(Word w) {
  final n = w.hanzi.length;
  return '$n ${store.course.hasCharacters ? 'caractère' : 'syllabe'}${n > 1 ? 's' : ''}'
      '${store.course.hasTones ? ' · les tons sont facultatifs en ${store.course.romanization}' : ''}';
}

class _CheckButton extends StatelessWidget {
  const _CheckButton(this.onPressed);
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => FilledButton(
    style: FilledButton.styleFrom(minimumSize: const Size.fromHeight(52)),
    onPressed: onPressed,
    child: const Text('Vérifier'),
  );
}

/// Words to put in order: a tap adds one to the sentence or takes it back.
class _Tiles extends StatelessWidget {
  const _Tiles({required this.options, required this.chosen, required this.right, required this.onTap});
  final List<Option> options, chosen;
  final bool? right;
  final ValueChanged<Option> onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final color = switch (right) {
      true => context.palette.success.color,
      false => cs.error,
      null => cs.outlineVariant,
    };
    Widget tile(Option o) => ActionChip(
      key: ObjectKey(o),
      label: Text(o.text, style: script(20)),
      onPressed: right == null ? () => onTap(o) : null,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          constraints: const BoxConstraints(minHeight: 72),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            border: Border.all(color: color, width: right == null ? 1 : 2),
            borderRadius: BorderRadius.circular(16),
          ),
          child: chosen.isEmpty
              ? Center(
                  child: Text('Touchez les mots dans l’ordre', style: TextStyle(color: cs.onSurfaceVariant)),
                )
              : Wrap(spacing: 8, runSpacing: 4, children: [for (final o in chosen) tile(o)]),
        ),
        const SizedBox(height: 16),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          alignment: WrapAlignment.center,
          children: [
            for (final o in options)
              if (!chosen.contains(o)) tile(o),
          ],
        ),
      ],
    );
  }
}

class _OptionTile extends StatelessWidget {
  const _OptionTile({
    required this.option,
    required this.kind,
    required this.state,
    required this.revealed,
    required this.onTap,
  });
  final Option option;
  final Kind kind;
  final bool? state; // true = the right answer, false = the wrong pick
  final bool revealed;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final success = context.palette.success;
    final (bg, fg, border) = switch (state) {
      true => (success.container, success.onContainer, success.color),
      false => (cs.errorContainer, cs.onErrorContainer, cs.error),
      null => (
        cs.surfaceContainerLow,
        cs.onSurface,
        revealed ? cs.outlineVariant.withValues(alpha: 0.5) : cs.outlineVariant,
      ),
    };
    final w = option.word;
    final label = switch (kind) {
      Kind.recall || Kind.cloze => Hanzi(option.text, w?.roman ?? '', size: 26, weight: FontWeight.w500, color: fg),
      Kind.tones => Roman(
        option.text,
        style: tt.titleLarge?.copyWith(color: fg),
        toneColors: revealed,
      ),
      _ => Text(option.text, style: tt.titleMedium?.copyWith(color: fg)),
    };
    final detail = w == null
        ? null
        : switch (kind) {
            Kind.recall || Kind.cloze => '${pronLine(w)} · ${w.fr}',
            Kind.tones => w.fr,
            _ => '${w.hanzi} · ${pronLine(w)}',
          };
    return AnimatedContainer(
      duration: const Duration(milliseconds: 200),
      decoration: BoxDecoration(
        color: bg,
        border: Border.all(color: border, width: state == null ? 1 : 2),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Align(alignment: Alignment.centerLeft, child: label),
                      if ((kind == Kind.recall || kind == Kind.cloze) && store.hints && !revealed && w != null)
                        Text(pronLine(w), style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
                      if (revealed && detail != null) Text(detail, style: script(13, color: fg.withValues(alpha: 0.8))),
                    ],
                  ),
                ),
                if (state != null)
                  Icon(
                    state! ? Icons.check_circle : Icons.cancel,
                    color: border,
                    semanticLabel: state! ? 'Bonne réponse' : 'Mauvaise réponse',
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _Feedback extends StatelessWidget {
  const _Feedback(this.ex, this.correct, this.onDone, {this.unknown = false, this.said});
  final Exercise ex;
  final bool correct, unknown;
  final ValueChanged<bool> onDone;
  final Word? said; // write: what was typed

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final success = context.palette.success;
    final (bg, fg, button) = correct
        ? (success.container, success.onContainer, success.color)
        : (cs.errorContainer, cs.onErrorContainer, cs.error);
    final w = ex.word;
    return Material(
      color: bg,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(correct ? Icons.check_circle : Icons.info, color: fg),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      correct
                          ? 'Bien joué !'
                          : unknown
                          ? 'La bonne réponse :'
                          : 'Pas tout à fait',
                      style: tt.titleLarge?.copyWith(color: fg, fontWeight: FontWeight.w700),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Réécouter',
                    onPressed: () => ex.sentence == null ? play(w) : speak(ex.sentence!.hanzi),
                    icon: Icon(Icons.volume_up_rounded, color: fg),
                  ),
                ],
              ),
              Text.rich(
                TextSpan(
                  style: tt.bodyLarge?.copyWith(color: fg),
                  children: [
                    TextSpan(
                      text: w.hanzi,
                      style: script(20, color: fg, weight: FontWeight.w600),
                    ),
                    TextSpan(text: '  ${pronLine(w)}\n${w.fr}'),
                    if (said case final s? when s != w)
                      TextSpan(text: '\nVotre réponse, ${s.hanzi} (${pronLine(s)}), est juste aussi.'),
                    if (ex.sentence case final e?) ...[
                      TextSpan(
                        text: '\n\n${e.hanzi}',
                        style: script(18, color: fg),
                      ),
                      if (e.roman.isNotEmpty && (store.pron != Pron.zhuyin || !store.course.hasZhuyin))
                        TextSpan(text: '\n${e.roman}'),
                      TextSpan(text: '\n${e.fr}'),
                    ],
                  ],
                ),
              ),
              const SizedBox(height: 14),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: button,
                  foregroundColor: correct ? success.onColor : cs.onError,
                  minimumSize: const Size.fromHeight(52),
                ),
                onPressed: () => onDone(correct),
                child: const Text('Continuer'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
