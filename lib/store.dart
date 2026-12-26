import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart' hide Row;
import 'package:sqlite3/sqlite3.dart' as sql show Row;

import 'audio.dart' show android;
import 'course.dart';
import 'theme.dart' show seeds;

/// A word of a course's deck: characters, romanization (pinyin), French gloss, and its
/// theme or level tag ('Salutations', '3 · Élémentaire', or Claude's tag for imports).
class Word {
  Word(this.lang, this.hanzi, this.roman, this.fr, this.tag, {this.zhuyin = '', this.imported = false});

  final String lang, hanzi, roman, zhuyin, fr, tag;
  final bool imported; // added from a Claude reply
  double ease = 2.5;
  double interval = 0; // days
  int reps = 0, lapses = 0;
  DateTime? due; // null = not learned yet
  late final String searchKey = plain('$roman $zhuyin $fr $tag');
  late final String sound = plain(roman);

  /// The first sense without notes: 'Bonjour (le matin) ; salut' → 'bonjour'.
  late final String core = plain(fr.split(';').first.replaceAll(RegExp(r'\(.*?\)'), '').trim());

  String get key => '$lang:$hanzi';
  bool get isNew => due == null;
  bool get mastered => interval >= 21;
  bool get weak => !isNew && !mastered && (lapses > 0 || ease < 2.3);

  /// '3 · Élémentaire' → 3; themed essentials and imports → 0.
  int get level => int.tryParse(tag.split(' ').first) ?? 0;

  factory Word.fromRow(sql.Row r, {bool imported = false}) =>
      Word(r['lang'], r['hanzi'], r['roman'], r['fr'], r['tag'], zhuyin: r['zhuyin'] ?? '', imported: imported);
}

enum Grade { again, hard, good, easy }

/// Next interval in days (simplified SM-2). A card reviewed ahead of time grows from the time
/// actually elapsed since its last review, never below its current interval when it's known.
double nextInterval(Word w, Grade g, DateTime now) {
  final early = w.due != null && w.due!.isAfter(now);
  final elapsed = early ? max(0.0, w.interval - w.due!.difference(now).inMinutes / 1440) : w.interval;
  final good = w.reps == 0
      ? 1.0
      : w.reps == 1
      ? 3.0
      : max(w.interval, elapsed * w.ease);
  return switch (g) {
    Grade.again => 0.0,
    Grade.hard => w.reps == 0 ? 0.25 : max(1.0, elapsed * 1.2),
    Grade.good => good,
    Grade.easy => max(4.0, good * 1.3),
  };
}

void applyGrade(Word w, Grade g, DateTime now) {
  final next = nextInterval(w, g, now);
  if (g == Grade.again) {
    w.reps = 0;
    w.lapses++;
    w.ease = max(1.3, w.ease - 0.2);
    w.interval = 0;
    w.due = now.add(const Duration(minutes: 1));
    return;
  }
  w.ease = (w.ease + const {Grade.hard: -0.15, Grade.good: 0.0, Grade.easy: 0.15}[g]!).clamp(1.3, 3.0);
  w.reps++;
  w.interval = next;
  w.due = now.add(Duration(minutes: (next * 1440).round()));
}

String formatInterval(double d) {
  if (d == 0) return '1 min';
  if (d < 1) return '${(d * 24).round()} h';
  if (d < 30) return '${d.round()} j';
  if (d < 365) return '${(d / 30).round()} mois';
  final years = (d * 10 / 365).round() / 10;
  return '${'$years'.replaceFirst('.0', '').replaceFirst('.', ',')} an${years < 2 ? '' : 's'}';
}

typedef Example = ({String hanzi, String roman, String fr});

/// A character: kind 'pictographic', 'ideographic', 'pictophonetic' or '' (unknown), its
/// components, which of them gives the meaning and which the sound, an English hint, and its
/// readings with their French meaning ('(en) …' when there's only an English one).
typedef Char = ({
  String hanzi,
  String kind,
  List<String> parts,
  String semantic,
  String phonetic,
  String hint,
  List<({String roman, String fr})> readings,
});

/// The reading of [c] said as [syllable] (same tone, else same letters), else its first one.
({String roman, String fr})? readingFor(Char c, String syllable) =>
    c.readings.where((r) => r.roman == syllable.toLowerCase()).firstOrNull ??
    c.readings.where((r) => plain(r.roman) == plain(syllable)).firstOrNull ??
    c.readings.firstOrNull;

/// A few new words taught together: introduced one by one, then practised.
class Lesson {
  Lesson(this.unit, this.number, this.words);
  final Unit unit;
  final int number; // within its unit, from 1
  final List<Word> words;

  bool get done => words.every((w) => !w.isNew);
  int get learned => words.where((w) => !w.isNew).length;
}

/// A run of lessons on one theme, or one part of a level ('Débutant · 2/6').
class Unit {
  Unit(this.section, this.title, {this.part = 1, this.parts = 1});
  final String section; // heading the unit is listed under
  final String title;
  final int part, parts;
  final List<Lesson> lessons = [];

  String get name => parts > 1 ? '$title · $part/$parts' : title;
  Iterable<Word> get words => lessons.expand((l) => l.words);
  int get size => lessons.fold(0, (n, l) => n + l.words.length);
  int get learned => lessons.fold(0, (n, l) => n + l.learned);
}

enum Pron { pinyin, zhuyin, both }

/// What the exercises train, each with its level (after the mastery tracking of m98/fluent).
enum Skill {
  reading('Lecture'),
  listening('Écoute'),
  tones('Tons'),
  writing('Écriture');

  const Skill(this.label);
  final String label;
}

/// A backup file's content, checked by [Store.parseBackup]: rows of the `progress` and `imported`
/// tables, and the state JSON.
typedef Backup = ({
  DateTime date,
  List<List<Object?>> progress,
  List<List<Object?>> imported,
  Map<String, Object?> state,
});

/// Two SQLite databases in the app support dir:
/// - dict.db: read-only copy of assets/dict.db (words of every course, example sentences),
///   recopied when assets/dict.version changes;
/// - user.db: progress(key, …) one row per learned word, imported (words from Claude),
///   meta('state' → JSON: course, settings, mistakes, streak and daily counters).
/// The API key is a file of its own, where Android's backup doesn't go.
/// The current course's deck is held in memory; example sentences are queried on demand.
class Store extends ChangeNotifier {
  static const lessonSize = 6, lessonsPerUnit = 8;
  static const normalRate = 0.42; // speechRate at which a voice pack's clips play as recorded

  late final Database dict, _db;
  late final String userDb; // its path, for the reminder that reads it from Kotlin
  late final File _keyFile;
  Course course = courses.first;
  final Map<String, List<Word>> _decks = {};
  final Map<String, Word> _byKey = {};
  List<Word> words = []; // current course, in study order (imports first)
  List<Unit> units = [];
  List<String> mistakes = []; // keys, most recent first
  Map<String, List<String>> _patterns = {}; // per course: recurring errors noted by Claude, most recent first
  Map<String, Map<String, List<num>>> _skills = {}; // per course and skill: recent accuracy (0-1), number of answers
  Map<String, Map<String, List<num>>> _answers = {}; // per course and day, two weeks: right answers, all answers
  int _streak = 0, _newToday = 0;
  String _lastDay = '';
  List<String> days = []; // days with activity, most recent last (for the streak calendar)

  // Settings.
  bool onboarded = false;
  int dailyGoal = 10; // new words a day
  Pron pron = Pron.pinyin;
  bool toneColors = true;
  bool hints = true; // pronunciation shown in exercises
  double speechRate = normalRate;
  Map<String, Map<String, String>> _voices = {}; // per course
  bool reminder = false; // daily notification (Reminder.kt)
  int reminderAt = 19 * 60; // minutes after midnight
  String apiKey = ''; // Claude API key (console.anthropic.com), see setApiKey; empty = hand prompts to the Claude app
  bool? preferLocal; // with a local model installed: whether it answers rather than Claude; null = not chosen yet
  bool _keyInFile = false; // until then, the key stays in the state JSON of older versions
  String about = ''; // the learner's own words: why they learn, interests, level (sent to Claude)
  ThemeMode themeMode = ThemeMode.system;
  bool dynamicColor = true;
  int seed = 0;

  /// Bumped when an appearance setting changes, so only then the app's theme is rebuilt.
  final appearance = ValueNotifier(0);

  /// [dir] is for tests (a temp dir); the app uses its support directory.
  Future<void> load({String? dir}) async {
    _keyFile = File('${dir ?? await android.invokeMethod<String>('noBackupDir')}/claude_api_key');
    dir ??= (await getApplicationSupportDirectory()).path;
    dict = await _openDict(dir);
    userDb = '$dir/user.db';
    _db = sqlite3.open(userDb)
      ..execute('PRAGMA journal_mode = WAL')
      ..execute('PRAGMA synchronous = NORMAL')
      ..execute(
        'CREATE TABLE IF NOT EXISTS progress(key TEXT PRIMARY KEY, ease REAL, interval REAL, reps INTEGER, '
        'lapses INTEGER, due INTEGER)',
      )
      ..execute(
        'CREATE TABLE IF NOT EXISTS imported(lang TEXT, hanzi TEXT, roman TEXT, zhuyin TEXT, fr TEXT, tag TEXT, '
        'added INTEGER, PRIMARY KEY(lang, hanzi))',
      )
      ..execute('CREATE TABLE IF NOT EXISTS meta(k TEXT PRIMARY KEY, v TEXT)');
    final state = _db.select("SELECT v FROM meta WHERE k = 'state'").firstOrNull;
    if (state == null) {
      await _migrate();
    } else {
      _read(jsonDecode(state['v']) as Map, onboarded: true);
    }
    await _upgrade();
    _loadDeck(course.id);
    _refresh();
  }

  /// Closes both databases (tests: so their directory can be deleted on Windows).
  void close() {
    dict.close();
    _db.close();
  }

  /// The state JSON. Older versions had no 'course' but 'active' languages (Taiwanese
  /// Hokkien was dropped: its progress rows stay in user.db, unused).
  void _read(Map j, {required bool onboarded}) {
    final active = (j['active'] as List?)?.cast<String>() ?? const [];
    course = courseById(j['course'] ?? active.firstWhere((l) => courses.any((c) => c.id == l), orElse: () => ''));
    this.onboarded = j['onboarded'] ?? onboarded;
    mistakes = List<String>.from(j['mistakes'] ?? []);
    _patterns = {for (final MapEntry(:key, :value) in (j['patterns'] as Map? ?? {}).entries) key: List.from(value)};
    Map<String, Map<String, List<num>>> counts(Object? v) => {
      for (final c in (v as Map? ?? {}).entries)
        c.key: {for (final e in (c.value as Map).entries) e.key: List<num>.from(e.value)},
    };
    _skills = counts(j['skills']);
    _answers = counts(j['answers']);
    _streak = j['streak'] ?? 0;
    _lastDay = j['lastDay'] ?? '';
    _newToday = j['newToday'] ?? 0;
    days = List<String>.from(j['days'] ?? [if (_lastDay.isNotEmpty) _lastDay]);
    dailyGoal = j['newPerDay'] ?? 10;
    pron = Pron.values.asNameMap()[j['pron']] ?? Pron.pinyin;
    toneColors = j['toneColors'] ?? true;
    hints = j['hints'] ?? true;
    speechRate = (j['speechRate'] as num?)?.toDouble() ?? normalRate;
    _voices = {for (final MapEntry(:key, :value) in (j['voices'] as Map? ?? {}).entries) key: Map.from(value)};
    // Older versions had one voice for every course: it goes to the one it speaks.
    if (j['voice'] case final Map v) {
      final owner = courses.where((c) => c.speaks('${v['locale']}')).firstOrNull;
      if (owner != null) _voices.putIfAbsent(owner.id, () => Map.from(v));
    }
    reminder = j['reminder'] ?? false;
    reminderAt = j['reminderAt'] ?? 19 * 60;
    apiKey = j['apiKey'] ?? '';
    about = j['about'] ?? '';
    preferLocal = j['preferLocal'];
    themeMode = ThemeMode.values.asNameMap()[j['themeMode']] ?? ThemeMode.system;
    dynamicColor = j['dynamicColor'] ?? true;
    seed = j['seed'] ?? 0;
  }

  /// Once per user.db (its user_version): moves the API key out of it, into a file Android doesn't
  /// back up, then rewrites the database so no page or WAL frame still holds the key. Whatever fails
  /// is tried again at the next launch; the key leaves the state JSON only once its file is written.
  Future<void> _upgrade() async {
    try {
      if (_keyFile.existsSync()) {
        apiKey = _keyFile.readAsStringSync();
      } else if (apiKey.isNotEmpty) {
        await _replace(_keyFile, utf8.encode(apiKey));
      }
      _keyInFile = true;
      if (_db.userVersion > 0) return;
      _db.execute("UPDATE imported SET tag = 'Assistant' WHERE tag = 'Assistant IA'");
      _saveMeta();
      _db
        ..execute('PRAGMA temp_store = MEMORY') // Android has no temp directory for SQLite
        ..execute('VACUUM');
      if (_db.select('PRAGMA wal_checkpoint(TRUNCATE)').first['busy'] == 0) _db.userVersion = 1;
    } on FileSystemException catch (e) {
      debugPrint('$e');
    } on SqliteException catch (e) {
      debugPrint('$e');
    }
  }

  Future<void> setApiKey(String key) async {
    await _replace(_keyFile, utf8.encode(key));
    _keyInFile = true;
    set(() => apiKey = key);
  }

  /// Writes [file] whole or not at all, even if the app is killed meanwhile.
  static Future<void> _replace(File file, List<int> bytes) async {
    await file.parent.create(recursive: true);
    final tmp = await File('${file.path}.tmp').writeAsBytes(bytes, flush: true);
    await tmp.rename(file.path);
  }

  static Future<Database> _openDict(String dir) async {
    final version = int.parse((await rootBundle.loadString('assets/dict.version')).trim());
    final file = File('$dir/dict.db');
    if (_userVersion(file) != version) {
      final data = await rootBundle.load('assets/dict.db');
      await _replace(file, data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes));
    }
    return sqlite3.open(file.path, mode: OpenMode.readOnly);
  }

  /// SQLite's user_version, read from the file header (bytes 60-63) without opening it.
  static int? _userVersion(File f) {
    if (!f.existsSync()) return null;
    final raf = f.openSync();
    try {
      raf.setPositionSync(60);
      final b = raf.readSync(4);
      return b.length == 4 ? ByteData.sublistView(b).getInt32(0) : null;
    } finally {
      raf.closeSync();
    }
  }

  /// One-time import of the SharedPreferences format 'db', from before user.db.
  Future<void> _migrate() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString('db');
    final j = raw == null ? null : jsonDecode(raw) as Map;
    _read(j ?? const {}, onboarded: j != null);
    if (j != null) {
      _db.execute('BEGIN');
      (j['progress'] as Map? ?? {}).forEach(
        (k, p) => _db.execute('INSERT OR REPLACE INTO progress VALUES (?,?,?,?,?,?)', [k, ...p]),
      );
      final imported = (j['imported'] as List? ?? []).cast<Map>();
      for (final (i, w) in imported.indexed) {
        final lang = w['lang'] ?? 'hok';
        if (!_isBundled(lang, w['hanzi'])) {
          _db.execute('INSERT OR IGNORE INTO imported VALUES (?,?,?,?,?,?,?)', [
            lang,
            w['hanzi'],
            w['roman'] ?? '',
            w['zhuyin'] ?? '',
            w['fr'],
            w['tag'] ?? 'Assistant',
            -i,
          ]);
        }
      }
      _db.execute('COMMIT');
    }
    _saveMeta();
    for (final k in ['db', 'state_tw', 'state']) {
      prefs.remove(k);
    }
  }

  bool _isBundled(String lang, String hanzi) =>
      dict.select('SELECT 1 FROM words WHERE lang = ? AND hanzi = ?', [lang, hanzi]).isNotEmpty;

  void _loadDeck(String lang) {
    if (_decks.containsKey(lang)) return;
    final progress = {
      for (final r in _db.select('SELECT * FROM progress WHERE key >= ? AND key < ?', ['$lang:', '$lang;']))
        r['key']: r,
    };
    final deck = <Word>[];
    final seen = <String>{};
    for (final w in [
      for (final r in _db.select(
        'SELECT lang, hanzi, roman, zhuyin, fr, tag FROM imported WHERE lang = ? ORDER BY added DESC',
        [lang],
      ))
        Word.fromRow(r, imported: true), // imports first: learned next
      for (final r in dict.select('SELECT * FROM words WHERE lang = ? ORDER BY pos', [lang])) Word.fromRow(r),
    ]) {
      if (!seen.add(w.hanzi)) continue;
      final p = progress[w.key];
      if (p != null) {
        w
          ..ease = p['ease']
          ..interval = p['interval']
          ..reps = p['reps']
          ..lapses = p['lapses']
          ..due = p['due'] == null ? null : DateTime.fromMillisecondsSinceEpoch(p['due']);
      }
      deck.add(w);
      _byKey[w.key] = w;
    }
    _decks[lang] = deck;
  }

  /// Splits the deck into units and lessons: each tag (theme, level, or Claude's tag for
  /// imports) is cut into lessons of [lessonSize] words, and long ones into units of
  /// [lessonsPerUnit] lessons.
  void _refresh() {
    words = _decks[course.id]!;
    final groups = <String, List<Word>>{};
    for (final w in words) {
      (groups['${w.imported ? 'import' : 'deck'}:${w.tag}'] ??= []).add(w);
    }
    units = [];
    for (final group in groups.values) {
      final w = group.first;
      final lessons = [
        for (var i = 0; i < group.length; i += lessonSize) group.sublist(i, min(i + lessonSize, group.length)),
      ];
      if (lessons.length > 1 && lessons.last.length < lessonSize ~/ 2) {
        lessons[lessons.length - 2].addAll(lessons.removeLast());
      }
      final (section, title) = w.imported
          ? ('Vos mots de l’assistant', w.tag)
          : w.level == 0
          ? ('Les essentiels', w.tag)
          : ('Niveau ${w.tag}', w.tag.substring(w.tag.indexOf(' · ') + 3));
      final parts = (lessons.length / lessonsPerUnit).ceil();
      for (var p = 0; p < parts; p++) {
        final unit = Unit(section, title, part: p + 1, parts: parts);
        final chunk = lessons.skip(p * lessonsPerUnit).take(lessonsPerUnit);
        unit.lessons.addAll([for (final (i, l) in chunk.indexed) Lesson(unit, i + 1, l)]);
        units.add(unit);
      }
    }
    notifyListeners();
  }

  /// The first lesson with words left to learn.
  Lesson? get nextLesson {
    for (final u in units) {
      for (final l in u.lessons) {
        if (!l.done) return l;
      }
    }
    return null;
  }

  void setCourse(Course c) {
    _loadDeck(c.id);
    course = c;
    _saveMeta();
    _refresh();
  }

  /// Settings: [update] changes fields, then they're saved and the UI rebuilt.
  void set(VoidCallback update, {bool appearance = false}) {
    update();
    _saveMeta();
    if (appearance) this.appearance.value++;
    notifyListeners();
  }

  /// {name, locale} of the TTS voice chosen for the course; null = the engine's default.
  Map<String, String>? get voice => _voices[course.id];
  set voice(Map<String, String>? v) => v == null ? _voices.remove(course.id) : _voices[course.id] = v;

  /// Saved as it's typed, without rebuilding the UI: nothing else shows it.
  void setAbout(String text) {
    about = text;
    _saveMeta();
  }

  /// Adds words not already known, first in their deck so they're the next ones taught.
  int addWords(Iterable<Word> list) {
    var n = 0;
    for (final w in list) {
      if (_byKey.containsKey(w.key) || _isBundled(w.lang, w.hanzi)) continue;
      _db.execute('INSERT OR IGNORE INTO imported VALUES (?,?,?,?,?,?,?)', [
        w.lang,
        w.hanzi,
        w.roman,
        w.zhuyin,
        w.fr,
        w.tag,
        DateTime.now().microsecondsSinceEpoch,
      ]);
      if (_db.updatedRows == 0) continue;
      final word = Word(w.lang, w.hanzi, w.roman, w.fr, w.tag, zhuyin: w.zhuyin, imported: true);
      _decks[w.lang]?.insert(0, word);
      _byKey[w.key] = word;
      n++;
    }
    _refresh();
    return n;
  }

  static String _day(DateTime d) => d.toIso8601String().substring(0, 10);
  String get _today => _day(DateTime.now());

  int get streak {
    final now = DateTime.now();
    return _lastDay == _today || _lastDay == _day(DateTime(now.year, now.month, now.day - 1)) ? _streak : 0;
  }

  bool get activeToday => _lastDay == _today;
  int get learnedToday => activeToday ? _newToday : 0;

  Iterable<Word> get learned => words.where((w) => !w.isNew);

  List<Word> get due {
    final now = DateTime.now();
    return words.where((w) => !w.isNew && !w.due!.isAfter(now)).toList()..sort((a, b) => a.due!.compareTo(b.due!));
  }

  /// Reviewing ahead: the [n] learned words that come up soonest but aren't due yet.
  List<Word> ahead([int n = 20]) {
    final now = DateTime.now();
    return (words.where((w) => !w.isNew && w.due!.isAfter(now)).toList()..sort((a, b) => a.due!.compareTo(b.due!)))
        .take(n)
        .toList();
  }

  /// What to practise next: the words due or missed lately, the hardest first, then the next lesson's.
  List<Word> practice([int n = 8]) => {
    ...due.where((w) => w.weak),
    ...mistakes.map(byKey).whereType<Word>().where((w) => w.lang == course.id),
    ...due,
    ...?nextLesson?.words.where((w) => w.isNew),
  }.take(n).toList();

  /// Reviews coming up on each of the next [n] days (index 0 = later today).
  List<int> forecast([int n = 7]) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final counts = List.filled(n, 0);
    for (final w in words) {
      if (w.isNew || !w.due!.isAfter(now)) continue;
      // Rounded: a day across a DST change lasts 23 or 25 h.
      final d = (DateTime(w.due!.year, w.due!.month, w.due!.day).difference(today).inHours / 24).round();
      if (d < n) counts[d]++;
    }
    return counts;
  }

  Word? byKey(String key) => _byKey[key];

  final _examples = <String, List<Example>>{};

  /// Example sentences: the dictionary's picks for the word, else, for an imported one, any containing it.
  /// (The dictionary's own words without picks have none: 천 'mille' isn't in 천만에요.)
  List<Example> examples(Word w) => _examples[w.key] ??= () {
    var rows = dict.select(
      'SELECT s.hanzi, s.roman, s.fr FROM examples e JOIN sentences s ON s.id = e.sid '
      'WHERE e.lang = ? AND e.hanzi = ? ORDER BY e.n',
      [w.lang, w.hanzi],
    );
    if (rows.isEmpty && w.imported) {
      rows = dict.select(
        'SELECT hanzi, roman, fr FROM sentences WHERE instr(hanzi, ?) > 0 ORDER BY length(hanzi) '
        'LIMIT 3',
        [w.hanzi],
      );
    }
    return [for (final r in rows) (hanzi: r['hanzi'] as String, roman: r['roman'] as String, fr: r['fr'] as String)];
  }();

  final _chars = <String, Char?>{};

  /// How a character is built and what it means (dict.db `chars`, from Make Me a Hanzi and CFDICT).
  Char? character(String c) => _chars.putIfAbsent(c, () {
    final r = dict.select('SELECT * FROM chars WHERE hanzi = ?', [c]).firstOrNull;
    if (r == null) return null;
    return (
      hanzi: c,
      kind: r['kind'] as String,
      parts: (r['parts'] as String).characters.toList(),
      semantic: r['semantic'] as String,
      phonetic: r['phonetic'] as String,
      hint: r['hint'] as String,
      readings: [
        for (final l in (r['readings'] as String).split('\n'))
          if (l.split('\t') case [final roman, final fr]) (roman: roman, fr: fr),
      ],
    );
  });

  /// Splits [text] into the course's words, longest match first ('我飽了' → 我 · 飽 · 了). Characters
  /// that start no word (punctuation, names) come back alone with a null word.
  // ponytail: greedy longest match, mis-splits some ambiguous runs; a word-frequency segmenter if it matters.
  List<(String, Word?)> segment(String text) {
    if (!course.hasCharacters) return _segmentWords(text);
    final c = text.characters.toList();
    final out = <(String, Word?)>[];
    for (var i = 0; i < c.length;) {
      var n = 1;
      Word? word;
      for (var len = min(8, c.length - i); len > 0; len--) {
        if (_byKey['${course.id}:${c.sublist(i, i + len).join()}'] case final w?) {
          (n, word) = (len, w);
          break;
        }
      }
      out.add((c.sublist(i, i + n).join(), word));
      i += n;
    }
    return out;
  }

  /// The romanization of [text], or null if the deck doesn't give that of each word as it's written.
  String? romanize(String text) {
    const marks = {'，': ',', '、': ',', '。': '.', '！': '!', '？': '?', '：': ':', '；': ';'};
    final out = StringBuffer();
    for (final (s, w) in segment(text)) {
      if (course.local.particles[s] case final p?) {
        out.write(' $p');
      } else if (w != null && w.hanzi == s && w.roman.isNotEmpty && !course.local.unsure.contains(s)) {
        out.write(' ${w.roman}');
      } else if (s.contains(RegExp(r'[\p{L}\p{N}]', unicode: true))) {
        return null;
      } else {
        out.write(marks[s] ?? s);
      }
    }
    return '$out'.replaceAll(RegExp(' +'), ' ').trim();
  }

  /// [segment] for languages written in words (Korean): each word linked to the longest deck word it
  /// is or starts with, the rest (particles, endings) left plain: 학교 · 에, 지내 (지내다) · 세요. One
  /// syllable only counts alone or before a particle, since 어떻게 is not 어 'oh' + 떻게.
  List<(String, Word?)> _segmentWords(String text) {
    final out = <(String, Word?)>[];
    for (final m in RegExp(r'[가-힣]+|[^가-힣]+').allMatches(text)) {
      final run = m[0]!;
      (String, Word)? hit;
      for (var len = run.length; len > 0 && hit == null && RegExp(r'[가-힣]').hasMatch(run); len--) {
        final head = run.substring(0, len), rest = run.substring(len);
        if (len == 1 && rest.isNotEmpty && !_particles.contains(rest)) continue;
        // A verb by its stem only when it's the start of a conjugated form (지내세요, not 지내다 itself).
        final w = _byKey['${course.id}:$head'] ?? (rest.isEmpty ? null : _byKey['${course.id}:$head다']);
        if (w != null) hit = (head, w);
      }
      if (hit case (final head, final w)) {
        out.add((head, w));
        if (run.length > head.length) out.add((run.substring(head.length), null));
      } else {
        out.add((run, null));
      }
    }
    return out;
  }

  static const _particles = {
    '은',
    '는',
    '이',
    '가',
    '을',
    '를',
    '에',
    '에서',
    '에게',
    '한테',
    '께',
    '의',
    '도',
    '만',
    '와',
    '과',
    '로',
    '으로',
    '랑',
    '이랑',
    '하고',
    '까지',
    '부터',
    '보다',
    '처럼',
    '요',
    '이에요',
    '예요',
    '이야',
    '야',
    '입니다',
    '이다',
    '들',
  };

  /// Review: the learner's own grade.
  void grade(Word w, Grade g) {
    _touchDay();
    if (w.isNew) _newToday++;
    applyGrade(w, g, DateTime.now());
    _db.execute('INSERT OR REPLACE INTO progress VALUES (?,?,?,?,?,?)', [
      w.key,
      w.ease,
      w.interval,
      w.reps,
      w.lapses,
      w.due?.millisecondsSinceEpoch,
    ]);
    if (g == Grade.again) _addMistake(w);
    _saveMeta();
    notifyListeners();
  }

  /// End of a lesson: the word goes into reviews, back sooner if it was missed.
  void learn(Word w, {bool stumbled = false}) => grade(w, stumbled ? Grade.hard : Grade.good);

  /// "I already know it": skipped in lessons, first review in a few days.
  void markKnown(Word w) => grade(w, Grade.easy);

  void quizAnswer(Word w, bool correct) {
    _touchDay();
    correct ? mistakes.remove(w.key) : _addMistake(w);
    _saveMeta();
    notifyListeners();
  }

  /// An answer to an exercise, for the skill's level and the week's figures; shown by nothing on the
  /// exercise's own page, so the UI isn't rebuilt.
  void recordAnswer(Skill skill, bool correct) {
    final right = correct ? 1 : 0;
    final s = (_skills[course.id] ??= {})[skill.name] ??= [0.0, 0];
    s[1]++;
    s[0] += (right - s[0]) / min(s[1], 20); // the average of the first 20, then mostly of the latest ones
    final days = _answers[course.id] ??= {};
    final d = days[_today] ??= [0, 0];
    d[0] += right;
    d[1]++;
    days.removeWhere((day, _) => day.compareTo(_day(DateTime.now().subtract(const Duration(days: 14)))) < 0);
    _saveMeta();
  }

  /// The current course's skills.
  List<Skill> get skills => [
    for (final s in Skill.values)
      if (s != Skill.tones || course.hasTones) s,
  ];

  /// Recent accuracy (0-1) and number of answers.
  ({double accuracy, int answers}) skill(Skill s) => switch (_skills[course.id]?[s.name]) {
    [final a, final n] => (accuracy: a.toDouble(), answers: n.toInt()),
    _ => (accuracy: 0, answers: 0),
  };

  /// 0 while there are too few answers to tell, then 1 to 5: fluent's thresholds.
  int skillLevel(Skill s) {
    final (:accuracy, :answers) = skill(s);
    if (answers < 5) return 0;
    final level = 1 + [.5, .65, .8, .9].where((t) => accuracy >= t).length;
    return answers < 20 ? min(level, 3) : level;
  }

  /// The skill to work on: one hardly practised, else the least accurate.
  Skill get weakestSkill {
    double rank(Skill s) => skillLevel(s) == 0 ? skill(s).answers / 100 - 1 : skill(s).accuracy;
    return skills.reduce((a, b) => rank(b) < rank(a) ? b : a);
  }

  /// Right and total answers of a day, [ago] days before today.
  ({int right, int total}) answers(int ago) {
    final now = DateTime.now();
    return switch (_answers[course.id]?[_day(DateTime(now.year, now.month, now.day - ago))]) {
      [final r, final t] => (right: r.toInt(), total: t.toInt()),
      _ => (right: 0, total: 0),
    };
  }

  void _touchDay() {
    if (_lastDay == _today) return;
    _streak = streak + 1;
    _lastDay = _today;
    _newToday = 0;
    days = [...days.where((d) => d != _today), _today];
    if (days.length > 60) days = days.sublist(days.length - 60);
  }

  void _addMistake(Word w) {
    mistakes
      ..remove(w.key)
      ..insert(0, w.key);
    if (mistakes.length > 30) mistakes.removeLast();
  }

  /// The current course's recurring errors, as Claude described them.
  List<String> get patterns => _patterns[course.id] ?? const [];

  void addPatterns(Iterable<String> list) {
    final l = _patterns.putIfAbsent(course.id, () => []);
    for (final p in list) {
      l
        ..remove(p)
        ..insert(0, p);
    }
    if (l.length > 12) l.removeRange(12, l.length);
    _saveMeta();
    notifyListeners();
  }

  void dropPattern(String p) => set(() => _patterns[course.id]?.remove(p));

  /// Everything but the API key, so it can go in a backup as is.
  Map<String, Object?> get _state => {
    'course': course.id,
    'onboarded': onboarded,
    'mistakes': mistakes,
    'patterns': _patterns,
    'skills': _skills,
    'answers': _answers,
    'streak': _streak,
    'lastDay': _lastDay,
    'newToday': _newToday,
    'days': days,
    'newPerDay': dailyGoal,
    'pron': pron.name,
    'toneColors': toneColors,
    'hints': hints,
    'speechRate': speechRate,
    'voices': _voices,
    'reminder': reminder,
    'reminderAt': reminderAt,
    'about': about,
    'preferLocal': preferLocal,
    'themeMode': themeMode.name,
    'dynamicColor': dynamicColor,
    'seed': seed,
  };

  void _saveMeta([Map<String, Object?>? state]) => _db.execute("INSERT OR REPLACE INTO meta VALUES ('state', ?)", [
    jsonEncode({...state ?? _state, if (!_keyInFile) 'apiKey': apiKey}),
  ]);

  static const _progressColumns = 'key, ease, interval, reps, lapses, due';
  static const _importedColumns = 'lang, hanzi, roman, zhuyin, fr, tag, added';

  /// Learned and imported words of every course, as [restore] would replace them.
  ({int learned, int imported}) get counts {
    int count(String table) => _db.select('SELECT count(*) AS n FROM $table').first['n'];
    return (learned: count('progress'), imported: count('imported'));
  }

  /// Progress, imported words, streak and settings as one JSON file, without the API key.
  String backup() => jsonEncode({
    'app': 'lllearner',
    'version': 1,
    'date': DateTime.now().toIso8601String(),
    'progress': _db.select('SELECT $_progressColumns FROM progress').rows,
    'imported': _db.select('SELECT $_importedColumns FROM imported').rows,
    'state': _state,
  });

  /// Checks a whole backup file, which can be any file; throws a user-facing message.
  static Backup parseBackup(List<int> bytes) {
    const invalid = 'Ce fichier n’est pas une sauvegarde de LLLearner, ou il est incomplet';
    Never fail() => throw const FormatException();
    try {
      final j = jsonDecode(utf8.decode(bytes)) as Map;
      if (j['app'] != 'lllearner') fail();
      if ((j['version'] as int) > 1) {
        throw 'Cette sauvegarde vient d’une version plus récente de LLLearner : mettez l’app à jour';
      }
      bool within(Object? v, num low, num high) => v is num && v >= low && v <= high;
      final progress = [for (final r in j['progress'] as List) (r as List).cast<Object?>()];
      for (final r in progress) {
        final ok = switch (r) {
          [String _, final ease, final interval, int reps, int lapses, final due] =>
            within(ease, 1, 10) &&
                within(interval, 0, 1e6) &&
                within(reps, 0, 1e9) &&
                within(lapses, 0, 1e9) &&
                (due == null || due is int && within(due, 0, 8.64e15)), // DateTime's limit
          _ => false,
        };
        if (!ok) fail();
      }
      final imported = [for (final r in j['imported'] as List) (r as List).cast<Object?>()];
      for (final r in imported) {
        if (r case [String _, String hanzi, String _, String _, String _, String _, int _] when hanzi.isNotEmpty) {
          continue;
        }
        fail();
      }
      // Read by a store of its own: a wrong type throws here, unknown fields are dropped.
      final s = Store().._read(j['state'] as Map, onboarded: true);
      if (s.dailyGoal < 1 ||
          s._streak < 0 ||
          s._newToday < 0 ||
          !within(s.speechRate, 0.2, 0.6) ||
          !within(s.reminderAt, 0, 24 * 60 - 1) ||
          !within(s.seed, 0, seeds.length - 1) ||
          s._voices.values.any((v) => v['name'] == null || v['locale'] == null) ||
          s._skills.values.expand((m) => m.values).any((v) => v.length != 2 || !within(v[0], 0, 1) || v[1] < 0) ||
          s._answers.values.expand((m) => m.values).any((v) => v.length != 2 || !within(v[0], 0, v[1]))) {
        fail();
      }
      return (date: DateTime.parse(j['date']), progress: progress, imported: imported, state: s._state);
    } on FormatException {
      throw invalid;
    } on TypeError {
      throw invalid;
    }
  }

  /// Replaces progress, imported words, streak and settings (not the API key) with a backup's, or
  /// changes nothing if it throws.
  void restore(Backup b) {
    void fill(String table, String columns, List<List<Object?>> rows) {
      _db.execute('DELETE FROM $table');
      final marks = List.filled(columns.split(',').length, '?').join(',');
      final insert = _db.prepare('INSERT OR REPLACE INTO $table($columns) VALUES ($marks)');
      try {
        rows.forEach(insert.execute);
      } finally {
        insert.close();
      }
    }

    _db.execute('BEGIN IMMEDIATE');
    try {
      fill('progress', _progressColumns, b.progress);
      fill('imported', _importedColumns, b.imported);
      _saveMeta(b.state);
      _db.execute('COMMIT');
    } catch (_) {
      if (!_db.autocommit) _db.execute('ROLLBACK'); // SQLite may have done it already (full disk)
      rethrow;
    }
    final key = apiKey;
    _read(b.state, onboarded: true);
    apiKey = key;
    _decks.clear();
    _byKey.clear();
    _loadDeck(course.id);
    appearance.value++;
    _refresh();
  }

  /// The words of a pasted Claude reply's JSON. Entries without hanzi or fr are skipped, and so
  /// are entries in a language that isn't a course; lang defaults to [lang].
  static List<Word> parseDeck(String text, {required String lang}) {
    String str(Object? v) => v is String ? v : '';
    return [
      for (final m in _jsonObjects(text))
        if (m['hanzi'] is String && m['fr'] is String && (m['lang'] == null || courses.any((c) => c.id == m['lang'])))
          Word(
            m['lang'] ?? lang,
            m['hanzi'],
            str(m['roman'] ?? m['pinyin']),
            m['fr'],
            m['tag'] is String ? m['tag'] : 'Assistant',
            zhuyin: str(m['zhuyin']),
          ),
    ];
  }

  /// The `{"erreur": "…"}` entries of the same JSON: recurring errors Claude noticed.
  static List<String> parsePatterns(String text) => [
    for (final m in _jsonObjects(text))
      if (m['erreur'] case final String e when e.trim().isNotEmpty) e.trim(),
  ];

  /// The objects of every JSON array in [text]; code fences, prose and other brackets ([nǐ hǎo])
  /// are ignored.
  static List<Map> _jsonObjects(String text) {
    final out = <Map>[];
    var end = 0;
    for (final start in RegExp(r'\[\s*\{').allMatches(text)) {
      if (start.start < end) continue; // inside the previous array
      var depth = 0;
      // Up to the matching ']'; strings are skipped whole, since they can hold brackets.
      for (final t in RegExp(r'"[^"\\]*(?:\\.[^"\\]*)*"|[\[\]]').allMatches(text, start.start)) {
        if (t[0] == '[') depth++;
        if (t[0] == ']') depth--;
        if (depth > 0) continue;
        try {
          out.addAll((jsonDecode(text.substring(start.start, t.end)) as List).whereType<Map>());
          end = t.end;
        } on FormatException {
          // Not JSON: another array may follow.
        }
        break;
      }
    }
    if (end == 0) throw const FormatException('aucun tableau JSON trouvé');
    return out;
  }
}

/// Imports the words and recurring errors of an assistant's reply: whether it had any, and a
/// user-facing message.
({bool ok, String message}) importDeck(String text) {
  String s(int n) => n > 1 ? 's' : '';
  try {
    final list = Store.parseDeck(text, lang: store.course.id), errors = Store.parsePatterns(text);
    final n = store.addWords(list), known = list.length - n;
    if (errors.isNotEmpty) store.addPatterns(errors);
    final msg = [
      if (list.isNotEmpty)
        '$n mot${s(n)} ajouté${s(n)} au début du parcours${known > 0 ? ', $known déjà connu${s(known)}' : ''}',
      if (errors.isNotEmpty) '${errors.length} erreur${s(errors.length)} à travailler notée${s(errors.length)}',
    ].join(' · ');
    return (ok: msg.isNotEmpty, message: msg.isEmpty ? 'Aucun mot valide trouvé' : msg);
  } catch (_) {
    return (ok: false, message: 'Aucun bloc de mots (JSON) trouvé dans la réponse de l’assistant');
  }
}

final store = Store();
final messenger = GlobalKey<ScaffoldMessengerState>();
final navigator = GlobalKey<NavigatorState>();

/// Text in the course language, with its locale so the right glyph variants are used
/// (traditional, Taiwan forms).
TextStyle script(double size, {Color? color, FontWeight? weight}) =>
    TextStyle(fontSize: size, color: color, fontWeight: weight, locale: store.course.locale, height: 1.25);

const _tones = {
  'áàâāǎ': 'a',
  'éèêēěë': 'e',
  'íìîīǐï': 'i',
  'óòôōǒő': 'o',
  'úùûūǔüǖǘǚǜ': 'u',
  'ḿ': 'm',
  'ńǹň': 'n',
  'ç': 'c',
};

final _letters = {
  for (final MapEntry(:key, :value) in _tones.entries)
    for (final c in key.codeUnits) c: value.codeUnitAt(0),
};

/// Lowercase without tone marks, accents or hyphens, for search ('xiexie' finds xièxie).
String plain(String s) {
  final out = StringBuffer();
  for (final c in s.toLowerCase().codeUnits) {
    // Combining marks, and ' ’ space -
    if (c >= 0x300 && c <= 0x36f || c == 0x27 || c == 0x2019 || c == 0x20 || c == 0x2d) continue;
    out.writeCharCode(_letters[c] ?? c);
  }
  return out.toString();
}
