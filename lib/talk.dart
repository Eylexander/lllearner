import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import 'audio.dart';
import 'chat.dart' show Bubble;
import 'local.dart' show sceneLine;
import 'store.dart';
import 'widgets.dart';

/// Hears when the learner has finished, from the volume of each tenth of a second. On native recordings with a
/// room's noise added, it cuts almost none short; in a loud street it may not end: they tap the button.
class Turn {
  final _levels = <int>[];
  int _voiced = 0, _quiet = 0;

  /// They said something, not just a click or a cough.
  bool get spoke => _voiced >= 3;

  /// Whether they finished: beginners search for their words, so a pause of 1.4 seconds. Everything is judged again
  /// from the quietest moment so far: they may have started before any silence.
  bool add(int level) {
    _levels.add(level);
    final voice = max(250, 2 * _levels.reduce(min));
    _voiced = _quiet = 0;
    for (final l in _levels) {
      if (l > voice) {
        _voiced++;
        _quiet = 0;
      } else if (++_quiet > 14 && !spoke) {
        _voiced = 0;
      }
    }
    return spoke && _quiet >= 14;
  }

  /// Nothing said for 8 seconds.
  bool get silent => !spoke && _quiet >= 80;
}

/// opening: the microphone is about to record, or its permission is being asked.
enum _Phase { speaking, opening, listening, thinking, paused }

/// A spoken conversation with the local assistant, like a phone call: it speaks, the microphone opens, and what was
/// said is answered without being checked. The text comes on demand, and as a whole at the end.
class TalkPage extends StatefulWidget {
  const TalkPage({
    required this.title,
    required this.role,
    required this.opening,
    required this.ask,
    required this.hear,
    this.prepare,
    this.write,
    this.close,
    super.key,
  });
  final String title, role; // role: who the learner talks to
  final Example opening;

  /// The next line, like [ChatPage.ask] and [ChatPage.hear].
  final Stream<String> Function(List<Map<String, String>> messages) ask;
  final Stream<String> Function(Uint8List pcm) hear;
  final Future<void> Function()? prepare; // loads the model while the first line is heard
  final VoidCallback? write; // the same scene, written
  final VoidCallback? close; // called when the page closes

  @override
  State<TalkPage> createState() => _TalkPageState();
}

class _TalkPageState extends State<TalkPage> {
  late final msgs = [
    {'role': 'user', 'content': '(La scène commence.)'},
    {'role': 'assistant', 'content': '${widget.opening.hanzi}\n${widget.opening.fr}'},
  ];
  var phase = _Phase.speaking;
  int step = 0; // changed by each new phase, so that what an earlier one was waiting for is dropped
  bool ready = false; // the model is loaded
  bool subtitles = false, ended = false;
  String? notice; // why it's paused
  int level = 0; // of the learner's voice

  Turn turn = Turn();
  Timer? listening; // polls the microphone
  StreamSubscription<String>? model;
  Completer<void> writing = Completer()..complete(); // what the model is writing: one thing at a time
  late final AppLifecycleListener lifecycle;

  @override
  void initState() {
    super.initState();
    lifecycle = AppLifecycleListener(onHide: () => _pause());
    _prepare();
    _say(widget.opening.hanzi);
  }

  Future<void> _prepare() async {
    try {
      await widget.prepare?.call();
    } catch (_) {
      return; // hearing will fail too, and tell
    }
    if (mounted) setState(() => ready = true);
  }

  @override
  void dispose() {
    lifecycle.dispose();
    _quiet();
    _stopModel();
    keepAwake(false);
    widget.close?.call();
    super.dispose();
  }

  bool get _answered => msgs.last['role'] == 'assistant';
  bool get _busy => phase == _Phase.thinking || phase == _Phase.opening;

  /// A line of the assistant's: the first one is written here, the others by the model.
  Example _line(int i) => i == 1 ? widget.opening : sceneLine(msgs[i]['content']!);

  /// Stops the voice and the microphone, and starts a phase.
  int _quiet() {
    listening?.cancel();
    if (phase == _Phase.listening) stopRecording().ignore();
    if (phase == _Phase.speaking) stopSpeech();
    level = 0;
    return ++step;
  }

  void _stopModel() {
    model?.cancel();
    if (!writing.isCompleted) writing.complete();
  }

  void _to(_Phase next, {String? why}) {
    keepAwake(next != _Phase.paused);
    setState(() {
      phase = next;
      notice = why;
    });
  }

  void _pause([String? why]) {
    if (!mounted || ended || (phase == _Phase.paused && why == null)) return;
    _quiet();
    if (phase == _Phase.thinking) _stopModel(); // asked again as a whole
    _to(_Phase.paused, why: why);
  }

  Future<void> _say(String line, {bool slow = false}) async {
    final at = _quiet();
    _to(_Phase.speaking);
    final heard = await speakToEnd(line, slow: slow);
    if (!mounted || at != step) return;
    if (!heard) subtitles = true; // no voice: they can read it
    _listen();
  }

  Future<void> _listen() async {
    final at = _quiet();
    _to(_Phase.opening);
    try {
      await startRecording();
    } on String catch (e) {
      if (mounted && at == step) _pause(e);
      return;
    }
    if (!mounted || at != step) return stopRecording().ignore();
    turn = Turn();
    _to(_Phase.listening);
    final since = Stopwatch()..start();
    var asking = false;
    listening = Timer.periodic(const Duration(milliseconds: 100), (_) async {
      if (since.elapsed >= maxRecording) return _answer();
      if (asking) return;
      asking = true;
      final levels = await recordedLevels();
      asking = false;
      if (!mounted || at != step) return;
      for (final l in levels) {
        if (turn.add(l)) return _answer();
      }
      if (turn.silent) return _pause('Touchez le micro quand vous êtes prêt.');
      if (levels.isNotEmpty) setState(() => level = levels.last);
    });
  }

  /// The learner finished: writes down what they said, then answers it.
  Future<void> _answer() async {
    if (phase != _Phase.listening) return;
    listening?.cancel();
    final at = ++step;
    level = 0;
    _to(_Phase.thinking);
    final pcm = await stopRecording();
    await writing.future;
    if (!mounted || at != step) return;
    var said = '';
    await _read(widget.hear(pcm), (text) => said = text, at);
    if (!mounted || at != step) return;
    said = said.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (said.isEmpty) return _pause('Rien entendu : touchez le micro pour réessayer.');
    msgs.add({'role': 'user', 'content': said});
    _reply();
  }

  Future<void> _reply() async {
    final at = _quiet();
    _to(_Phase.thinking);
    final asked = [...msgs];
    final reply = {'role': 'assistant', 'content': ''};
    var speaking = false;
    void say() {
      speaking = true;
      msgs.add(reply);
      _say(sceneLine(reply['content']!).hanzi);
    }

    // The line is spoken as soon as it's written: its French comes meanwhile.
    await _read(widget.ask(asked), (text) {
      reply['content'] = text.trim();
      if (speaking) {
        setState(() {});
      } else if (store.course.local.translates && text.trimLeft().contains('\n')) {
        say();
      }
    }, at);
    if (!mounted || at != step || speaking) return;
    reply['content']!.isEmpty ? _pause('Pas de réponse : touchez le micro pour réessayer.') : say();
  }

  /// Gives the text of [pieces] as it grows, until its end; an error pauses the conversation, if it's still at [at].
  Future<void> _read(Stream<String> pieces, void Function(String text) onText, int at) {
    final end = writing = Completer<void>();
    final text = StringBuffer();
    model = pieces.listen(
      (piece) {
        ready = true;
        text.write(piece);
        onText('$text');
      },
      onError: (e) {
        end.complete();
        if (at == step) _pause(e is String ? e : 'Une erreur est survenue : touchez le micro pour réessayer.');
      },
      onDone: end.complete,
      cancelOnError: true,
    );
    return end.future;
  }

  void _tap() => switch (phase) {
    _Phase.speaking => _listen(), // they interrupt
    _Phase.listening => _answer(),
    _Phase.opening || _Phase.thinking => null,
    _Phase.paused => _answered ? _listen() : _reply(),
  };

  void _repeat() => _say(_line(msgs.length - 1).hanzi, slow: true);

  /// The last thing heard was wrong: it's forgotten, with its answer.
  void _retry() {
    _stopModel();
    msgs.removeRange(msgs.length - 2, msgs.length);
    _listen();
  }

  void _end() {
    _quiet();
    _stopModel();
    setState(() {
      phase = _Phase.paused;
      ended = true;
      if (!_answered) msgs.removeLast();
    });
    keepAwake(false);
  }

  String get _status =>
      notice ??
      switch (phase) {
        _Phase.speaking => 'Écoutez…',
        _Phase.opening => 'À vous !',
        _Phase.listening => turn.spoke ? 'Je vous écoute…' : 'À vous !',
        _Phase.thinking => ready ? 'Un instant…' : 'Chargement de l’assistant : jusqu’à une minute la première fois…',
        _Phase.paused => 'En pause',
      };

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      title: Text(widget.title),
      actions: [
        if (!ended && widget.write != null)
          IconButton(tooltip: 'Écrire plutôt', onPressed: widget.write, icon: const Icon(Icons.keyboard_outlined)),
        if (!ended && msgs.length > 2) TextButton(onPressed: _end, child: const Text('Terminer')),
        const SizedBox(width: 8),
      ],
    ),
    body: SafeArea(child: ended ? _transcript() : _call(context)),
  );

  /// What was said, to look at the words afterwards.
  Widget _transcript() => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      for (var i = 1; i < msgs.length; i++)
        Bubble(mine: msgs[i]['role'] == 'user', child: ExampleTile(msgs[i]['role'] == 'user' ? _said(i) : _line(i))),
      const Padding(
        padding: EdgeInsets.all(8),
        child: Text(
          'Touchez un mot pour le traduire. Vos phrases sont celles que l’assistant a entendues : il se trompe parfois.',
          textAlign: TextAlign.center,
        ),
      ),
    ],
  );

  Example _said(int i) {
    final said = msgs[i]['content']!;
    return (hanzi: said, roman: store.romanize(said) ?? '', fr: '');
  }

  Widget _call(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final heard = msgs.lastIndexWhere((m) => m['role'] == 'user');
    final spoken = msgs.lastIndexWhere((m) => m['role'] == 'assistant');
    final still = MediaQuery.disableAnimationsOf(context);
    final (icon, label) = switch (phase) {
      _Phase.speaking => (Icons.volume_up, 'Répondre maintenant'),
      _Phase.opening || _Phase.listening => (Icons.mic, 'J’ai fini'),
      _Phase.thinking => (Icons.more_horiz, 'L’assistant réfléchit'),
      _Phase.paused => (Icons.mic_none, 'Reprendre'),
    };
    final on = phase == _Phase.listening;
    // The ring grows with the learner's voice: they see that they're heard.
    final ring = 148.0 + (on && !still ? 60 * min(1, level / 4000) : 0);
    return Padding(
      padding: const EdgeInsets.all(20),
      child: Column(
        children: [
          Text(
            widget.role[0].toUpperCase() + widget.role.substring(1),
            textAlign: TextAlign.center,
            style: tt.titleMedium?.copyWith(color: cs.onSurfaceVariant),
          ),
          Expanded(
            child: Center(
              child: SingleChildScrollView(
                child: Column(
                  children: [
                    if (heard > 0) ...[
                      Text('Entendu', style: tt.labelMedium?.copyWith(color: cs.onSurfaceVariant)),
                      Text(
                        _said(heard).roman.isEmpty ? _said(heard).hanzi : _said(heard).roman,
                        textAlign: TextAlign.center,
                        style: script(16, color: cs.onSurfaceVariant),
                      ),
                      const SizedBox(height: 24),
                    ],
                    if (subtitles) _Subtitles(_line(spoken)),
                  ],
                ),
              ),
            ),
          ),
          SizedBox(
            height: 212,
            child: Center(
              child: AnimatedContainer(
                duration: Duration(milliseconds: still ? 0 : 120),
                width: ring,
                height: ring,
                alignment: Alignment.center,
                decoration: BoxDecoration(shape: BoxShape.circle, color: on ? cs.primaryContainer : null),
                child: SizedBox.square(
                  dimension: 128,
                  child: IconButton.filled(
                    tooltip: label,
                    onPressed: _busy ? null : _tap,
                    icon: Icon(icon, size: 56),
                    style: phase == _Phase.speaking
                        ? IconButton.styleFrom(
                            backgroundColor: cs.secondaryContainer,
                            foregroundColor: cs.onSecondaryContainer,
                          )
                        : null,
                  ),
                ),
              ),
            ),
          ),
          Semantics(
            liveRegion: true,
            child: Text(_status, textAlign: TextAlign.center, style: tt.titleMedium),
          ),
          const SizedBox(height: 16),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            children: [
              TextButton.icon(
                onPressed: _busy ? null : _repeat,
                icon: const Icon(Icons.replay),
                label: const Text('Répéter'),
              ),
              TextButton.icon(
                onPressed: () => setState(() => subtitles = !subtitles),
                icon: Icon(subtitles ? Icons.subtitles : Icons.subtitles_outlined),
                label: Text(subtitles ? 'Masquer' : 'Sous-titres'),
              ),
              TextButton.icon(
                onPressed: _answered && msgs.length > 2 && !_busy ? _retry : null,
                icon: const Icon(Icons.hearing_disabled_outlined),
                label: const Text('Ce n’est pas ce que j’ai dit'),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Pronunciation and French first: this is about speaking.
class _Subtitles extends StatelessWidget {
  const _Subtitles(this.line);
  final Example line;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final roman = line.roman.isNotEmpty && (store.pron != Pron.zhuyin || !store.course.hasZhuyin);
    return Column(
      children: [
        if (roman)
          Text(
            line.roman,
            textAlign: TextAlign.center,
            style: tt.headlineSmall?.copyWith(color: cs.primary),
          ),
        if (line.fr.isNotEmpty) Text(line.fr, textAlign: TextAlign.center, style: tt.bodyLarge),
        const SizedBox(height: 8),
        Text(
          line.hanzi,
          textAlign: TextAlign.center,
          style: script(roman ? 16 : 24, color: roman ? cs.onSurfaceVariant : null),
        ),
      ],
    );
  }
}
