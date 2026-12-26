import 'store.dart' show Example;

// What the local assistant (local.dart, correction.dart) needs of each course. The prompts, the rules
// and the filters were evaluated together on 224 sentences (test/correction_fixture.json): on its own,
// the small model misses a fifth of the errors and "corrects" one right sentence in seven. Change one,
// and run them again with the real model.

/// The label of the conversation about the learner's own life.
const friend = 'Faire connaissance';

/// An error found in the learner's sentence: its key in [explanations], and the corrected sentence.
typedef Fix = ({String error, String sentence});

/// A role-play: where, who the model plays, and its first line, written here.
typedef Scene = ({String place, String role, Example opening});

class LocalCourse {
  const LocalCourse({
    required this.writing,
    required this.scene,
    required this.scenes,
    required this.talk,
    required this.remind,
    required this.hear,
    required this.correct,
    required this.turns,
    required this.findError,
    required this.filter,
    this.unsure = '',
    this.particles = const {},
    this.translates = true,
  });

  final String writing; // how to write the language, in the chat's prompt
  final String scene; // the role-play's prompt, with {personnage} and {lieu}
  final Map<String, Scene> scenes; // the keys of Course.scenarios
  final String talk; // the spoken conversation's prompt, like [scene]
  final String remind; // repeated after each of the learner's lines, or the model forgets to ask and to doubt
  final String hear; // the prompt that writes down what the learner says
  final String correct; // the correction's prompt
  final List<(String, String, String)> turns; // worked examples for it: sentence, correction, explanation

  /// The known error in a sentence, by rules alone: a key of [explanations].
  final String? Function(String sentence) findError;

  /// What to show of the model's version of a sentence: only a change that corrects a known error.
  final Fix? Function(String sentence, String corrected) filter;

  /// Characters the deck reads otherwise than sentences do (地 dì, but de after an adjective): not romanized.
  final String unsure;

  /// How the particles of spoken language are read, where the deck has another reading, or none.
  final Map<String, String> particles;

  /// Whether the French of the model's lines in a role-play is right often enough to be shown.
  final bool translates;
}

/// What is shown for each known error, instead of the model's own explanations.
/// Interface text, written by Claude: never use it as training data.
const explanations = {
  // Mandarin
  'mesure':
      '個 ne va pas avec tous les noms : entre un nombre (ou 這, 那) et un nom, il faut le classificateur de ce nom. '
      'Exemple : 一本書, un livre ; 兩隻貓, deux chats.',
  'buyou': '有 se nie toujours avec 沒, jamais avec 不. Exemple : 我沒有時間, je n’ai pas le temps.',
  'bi':
      'Dans une comparaison avec 比, l’adjectif ne prend pas 很. Exemple : 他比我高, il est plus grand que moi. '
      'Pour insister : 他比我更高.',
  'meile':
      'Pour dire qu’une action n’a pas eu lieu, 沒 (ou 沒有) suffit : le verbe ne prend pas 了. '
      'Exemple : 我沒看電影, je n’ai pas vu de film.',
  'temps':
      'Le moment se place avant le verbe, au début de la phrase ou juste après le sujet, pas à la fin. '
      'Exemple : 我明天去台北, je vais à Taipei demain.',
  'lieu':
      'Le lieu de l’action, avec 在, se place avant le verbe, pas à la fin. '
      'Exemple : 我在家吃飯, je mange à la maison.',
  'er_liang':
      'Devant un classificateur, « deux » se dit 兩, pas 二. Exemple : 兩個人, deux personnes. '
      '二 reste dans les nombres composés : 十二個人, douze personnes.',
  'ma_interrogatif':
      'Une question qui contient déjà un mot interrogatif (什麼, 誰, 哪, 怎麼…) ne prend pas 嗎. '
      'Exemple : 你要買什麼？, que veux-tu acheter ? 嗎 n’est possible que si ce mot veut dire « quelque chose » ou '
      '« quelqu’un ».',
  'place_ye_dou':
      '也 (aussi) et 都 (tous) se placent après le sujet, juste avant le verbe ou l’adjectif. '
      'Exemple : 我也喜歡茶, j’aime aussi le thé.',
  // Korean
  'eulreul':
      'La particule d’objet dépend de la fin du nom : 을 après une consonne, 를 après une voyelle. '
      'Exemple : 밥을 먹어요, je mange du riz ; 사과를 먹어요, je mange une pomme.',
  'objet_iga':
      'Ce que l’on fait, aime ou mange est l’objet du verbe : il prend 을 ou 를, pas 이 ou 가. '
      'Exemple : 저는 커피를 좋아해요, j’aime le café.',
  'eun_neun':
      'La particule de thème dépend de la fin du nom : 은 après une consonne, 는 après une voyelle. '
      'Exemple : 동생은, 저는.',
  'i_ga':
      'La particule de sujet dépend de la fin du nom : 이 après une consonne, 가 après une voyelle. '
      'Exemple : 물이 있어요, il y a de l’eau ; 친구가 와요, un ami vient.',
  'eseo_e': 'Le lieu où se passe une action prend 에서, pas 에. Exemple : 도서관에서 공부해요, j’étudie à la bibliothèque.',
  'e_eseo':
      'Pour dire où l’on est (있다, 없다) ou où l’on va (가다, 오다), le lieu prend 에, pas 에서. '
      'Exemple : 집에 있어요, je suis à la maison ; 학교에 가요, je vais à l’école.',
  'ieyo_yeyo':
      '« C’est » se dit 이에요 après une consonne et 예요 après une voyelle. '
      'Exemple : 학생이에요, c’est un étudiant ; 친구예요, c’est un ami.',
  'nombre':
      'Devant un compteur, 하나, 둘, 셋 et 넷 deviennent 한, 두, 세 et 네. '
      'Exemple : 커피 두 잔 주세요, deux cafés, s’il vous plaît.',
  'passe':
      'Avec un moment passé (어제, 지난주, 작년…), le verbe se met au passé, en -았어요 ou -었어요. '
      'Exemple : 어제 영화를 봤어요, hier, j’ai vu un film.',
  'futur':
      'Avec un moment à venir (내일, 다음 주, 내년…), le verbe ne se met pas au passé. '
      'Exemple : 내일 비가 올 거예요, il pleuvra demain.',
  'go_sipda':
      '« Vouloir faire » se dit avec le radical du verbe suivi de 고 싶다, sans -다. '
      'Exemple : 저는 자고 싶어요, je veux dormir.',
};

// The rules and filters, in the order of the evaluated Python version, but stricter: they stay silent where a
// correct sentence looks the same (第二次, 你知道他是誰嗎, 내일 만나기로 했어요). test/correction_test.dart checks them.

const _times = '昨天|今天|明天|每天|今晚|昨晚|明年|去年|今年|晚上|早上|現在|下週|上週';
const _asking = '什麼|誰|哪|怎麼|多少|幾';
const _askingInside = '知道|記得|曉得|告訴|有|想|要|會|能|可以'; // 你知道他是誰嗎, 有什麼問題嗎: correct with 嗎
const _classifiers = '本張條輛杯件雙把封棵隻位顆塊支枝間家台瓶首部';
const _numbers = '一二兩三四五六七八九十這那每幾半';

String? _manError(String s) {
  bool has(String r) => RegExp(r).hasMatch(s);
  if (s.contains('不有')) return 'buyou';
  if (has('比[^，。？較賽如方]{1,8}很')) return 'bi';
  if (has('沒有?(?!人|收)[^，。？有]{1,3}了[^，。？嗎吧呢]')) return 'meile';
  if (has('[^，。？是在從到的個過於比]($_times)[。？]?\$') && _letters(s).length > 5) return 'temps';
  if (has('(?<![十百千零第期拜月])二[個位隻本張條件次]')) return 'er_liang';
  return null;
}

/// The sentence without punctuation or spaces, full-width letters and digits made ordinary.
String _letters(String s) => String.fromCharCodes([
  for (final c in s.replaceAll('臺', '台').replaceAll(RegExp(r'[^\p{L}\p{N}]', unicode: true), '').runes)
    c >= 0xff01 && c <= 0xff5e ? c - 0xfee0 : c,
]);

Fix? _manFilter(String sentence, String corrected) {
  final a = _letters(sentence), b = _letters(corrected);
  String? error() {
    if (a == b) return null;
    if (a.replaceAll('不有', '沒有') == b) return 'buyou';
    if (a.contains('比') && (a.replaceAll('很', '') == b || a.replaceAll('很', '更') == b)) return 'bi';
    if (a.contains('沒')) {
      for (var i = 0; i < a.length - 1; i++) {
        if (a[i] == '了' && a.replaceRange(i, i + 1, '') == b) return 'meile';
      }
    }
    if (a.replaceAll('二', '兩') == b) return 'er_liang';
    if (a.endsWith('嗎') &&
        a.substring(0, a.length - 1) == b &&
        a.contains(RegExp(_asking)) &&
        !a.contains(RegExp(_askingInside))) {
      return 'ma_interrogatif';
    }
    var i = 0;
    while (i < a.length && i < b.length && a[i] == b[i]) {
      i++;
    }
    if (i < b.length && _classifiers.contains(b[i])) {
      final rest = b.substring(i + 1);
      if (i < a.length && a[i] == '個' && a.substring(i + 1) == rest) return 'mesure';
      if (i > 0 && _numbers.contains(a[i - 1]) && a.substring(i) == rest) return 'mesure';
    }
    String sorted(String s) => (s.split('')..sort()).join();
    if (sorted(a) != sorted(b)) return null;
    if (RegExp('($_times)\$').firstMatch(a)?[0] case final m? when !b.endsWith(m)) return 'temps';
    if (RegExp('在.+\$').firstMatch(a)?[0] case final m? when !b.endsWith(m) && b.contains(m)) return 'lieu';
    return a.contains(RegExp('[也都]')) ? 'place_ye_dou' : null;
  }

  return switch (error()) {
    final e? => (error: e, sentence: corrected.trim()),
    null => null,
  };
}

/// The number of a hangul syllable's final consonant (0: none), or null for another character.
int? _final(String c) => c.compareTo('가') >= 0 && c.compareTo('힣') <= 0 ? (c.codeUnitAt(0) - 0xac00) % 28 : null;

/// Whether a syllable ends in ㅆ, the past's mark, 있 and 겠 aside.
bool _past(String word) => word.split('').any((c) => _final(c) == 20 && !'있겠'.contains(c));

/// Whether a past verb can follow a moment to come: 내일 만나기로 했어요 (we agreed to), 내일 온다고 했어요 (said that).
bool _reported(Iterable<String> words) => words.any((w) => w.contains(RegExp(r'(고|기로|줄)$')));

String? _korError(String s) {
  bool has(String r) => RegExp(r).hasMatch(s);
  final words = [for (final m in RegExp('[가-힣]+').allMatches(s)) m[0]!];
  for (final w in words) {
    // Nouns in 을, and verbs that lose their ㅅ (낫다 → 나을).
    if (w.length < 2 || w == '겨를' || w.contains(RegExp(r'[마가노지나이부그저]을$'))) continue;
    final closed = _final(w[w.length - 2])! > 0;
    if (w.endsWith('을') && !closed || w.endsWith('를') && closed) return 'eulreul';
  }
  if (has('(하나|둘|셋|넷) (명|개|잔|권|마리|장|병|시간|살|대|번|그릇)')) return 'nombre';
  // Not when the moment may belong to a verb before a noun: 어제 산 책이에요.
  final described = words.any((w) => w != '지난' && !w.contains(RegExp(r'[은는]$')) && _final(w[w.length - 1]) == 4);
  if (words.isNotEmpty && has('(어제|작년|그저께)(?!만큼|보다|처럼)|지난') && !described && !words.any(_past)) return 'passe';
  if (words.isNotEmpty && has('내일|다음 (주|달|해)|내년') && _past(words.last) && !_reported(words)) return 'futur';
  if (has('다 싶(어|다|습)')) return 'go_sipda';
  return null;
}

const _particles = [
  ('을', '를', 'eulreul'),
  ('를', '을', 'eulreul'),
  ('이', '을', 'objet_iga'),
  ('가', '를', 'objet_iga'),
  ('은', '는', 'eun_neun'),
  ('는', '은', 'eun_neun'),
  ('이', '가', 'i_ga'),
  ('가', '이', 'i_ga'),
  ('에', '에서', 'eseo_e'),
  ('에서', '에', 'e_eseo'),
  ('예요', '이에요', 'ieyo_yeyo'),
  ('이에요', '예요', 'ieyo_yeyo'),
];

/// Keeps the first word whose change is known, and only that one: the model also rewrites speech levels.
Fix? _korFilter(String sentence, String corrected) {
  final word = RegExp('[가-힣0-9A-Za-z]+');
  final before = word.allMatches(sentence).toList(), after = word.allMatches(corrected).toList();
  if (before.length != after.length) return null;
  final liking = RegExp(r'(?<!고) (좋(?!아하|아해)|싫(?!어하|어해)|있|없|아니|되|돼|필요)[가-힣]*[^가-힣]*$'); // not 먹고 있다
  for (var i = 0; i < before.length; i++) {
    final x = before[i][0]!, y = after[i][0]!;
    if (x == y) continue;
    Fix fix(String error) => (error: error, sentence: sentence.replaceRange(before[i].start, before[i].end, y));
    for (final (p, q, error) in _particles) {
      if (x.length <= p.length || !x.endsWith(p)) continue;
      final stem = x.substring(0, x.length - p.length);
      if (stem + q != y) continue;
      // What one likes with 좋다, what there is, what one lacks: 저는 커피가 좋아요 is correct.
      if (error == 'objet_iga' && liking.hasMatch(corrected)) {
        continue;
      }
      final last = _final(stem[stem.length - 1]);
      final agrees = last != null && (last > 0) == '을은이'.contains(q);
      if (!agrees && const {'eulreul', 'eun_neun', 'i_ga'}.contains(error)) continue;
      return fix(error);
    }
    if (const {'하나': '한', '둘': '두', '셋': '세', '넷': '네'}[x] == y) return fix('nombre');
    if (i == before.length - 1) {
      if (sentence.contains(RegExp('어제|지난|작년|그저께')) && _past(y) && !_past(x)) return fix('passe');
      if (sentence.contains(RegExp('내일|다음|내년')) && _past(x) && !_past(y)) {
        return _reported(before.map((m) => m[0]!)) ? null : fix('futur');
      }
      if (x.contains('싶')) return null;
    }
    if (x.endsWith('다') && '${x.substring(0, x.length - 1)}고' == y) return fix('go_sipda');
  }
  return null;
}

const manLocal = LocalCourse(
  unsure: '地',
  particles: {'啊': 'a', '呀': 'ya', '喔': 'o', '耶': 'ye', '蛤': 'há'},
  writing: 'Explique toujours en français. Les mots et exemples chinois, écris-les en caractères traditionnels de Taïwan, jamais simplifiés : 請 et pas 请, 嗎 et pas 吗, 這 et pas 这, 學 et pas 学.',
  scene: '''
Tu joues {personnage}. La scène se passe {lieu}, à Taïwan. En face de toi, un francophone débutant en mandarin joue l'autre personnage.
Réponds toujours en deux lignes, sans rien d'autre :
1. ta réplique : une seule phrase courte et simple, en caractères traditionnels de Taïwan (jamais simplifiés : 請 et pas 请, 嗎 et pas 吗, 這 et pas 这), qui répond à ce qu'il vient de dire et fait avancer la scène ;
2. sa traduction en français, jamais en anglais.
S'il pose une question, c'est toi qui sais : réponds-y, en inventant un prix, un chemin ou un nom s'il le faut. Ne répète pas sa question et ne corrige pas ses phrases.''',
  scenes: {
    'Marché de nuit': (
      place: 'au marché de nuit',
      role: 'un marchand ambulant qui vend à manger',
      opening: (hanzi: '歡迎！想吃什麼？', roman: 'Huānyíng! Xiǎng chī shénme?', fr: 'Bienvenue ! Vous voulez manger quoi ?'),
    ),
    'Boutique de thé': (
      place: 'dans une boutique de thé aux perles',
      role: 'l’employé de la boutique de thé',
      opening: (hanzi: '您好，請問要喝什麼？', roman: 'Nín hǎo, qǐngwèn yào hē shénme?', fr: 'Bonjour, que voulez-vous boire ?'),
    ),
    'Métro': (
      place: 'dans le métro de Taipei',
      role: 'un passant qui connaît bien le métro',
      opening: (hanzi: '你好，需要幫忙嗎？', roman: 'Nǐ hǎo, xūyào bāngmáng ma?', fr: 'Bonjour, vous avez besoin d’aide ?'),
    ),
    'Restaurant': (
      place: 'au restaurant',
      role: 'le serveur du restaurant',
      opening: (
        hanzi: '歡迎光臨！請問幾位？',
        roman: 'Huānyíng guānglín! Qǐngwèn jǐ wèi?',
        fr: 'Bienvenue ! Vous êtes combien ?',
      ),
    ),
    friend: (
      place: 'pendant une première rencontre',
      role: 'un nouvel ami du pays, curieux de tout',
      opening: (hanzi: '你好！你叫什麼名字？', roman: 'Nǐ hǎo! Nǐ jiào shénme míngzi?', fr: 'Salut ! Comment tu t’appelles ?'),
    ),
    'Médecin': (
      place: 'chez le médecin',
      role: 'le médecin',
      opening: (hanzi: '請坐。你哪裡不舒服？', roman: 'Qǐng zuò. Nǐ nǎlǐ bù shūfú?', fr: 'Asseyez-vous. Où avez-vous mal ?'),
    ),
  },
  talk: '''
Tu joues {personnage}. La scène se passe {lieu}, à Taïwan. Tu parles à voix haute avec un francophone débutant en mandarin, comme avec un copain : jamais 您 ni 請問.
Réponds toujours en deux lignes, sans pinyin ni rien d'autre :
1. ta réplique, comme on parle dans la rue à Taïwan : deux ou trois mots pour réagir, puis une seule question courte et simple. En caractères traditionnels (jamais simplifiés : 請 et pas 请, 嗎 et pas 吗, 這 et pas 这), avec des mots de tous les jours et les particules 喔, 啊, 啦, 耶 ;
2. sa traduction en français, jamais en anglais.
Exemples de répliques : 喔，不錯耶！要大杯還是小杯？ 真的喔？那你住哪裡？ 好啊，沒問題！還要什麼？
Reste {personnage} : c'est toi qui connais les prix, les chemins et la carte, ne les lui demande jamais.
C'est toi qui mènes la conversation : ta réplique finit toujours par une nouvelle question, jamais une question déjà posée. S'il pose une question, réponds-y d'abord, en inventant un prix, un chemin ou un nom s'il le faut, puis pose la tienne.
Une machine écrit ce qu'il dit et entend parfois mal. Si sa phrase ne veut rien dire, ne devine pas : demande-lui de répéter, par exemple 蛤？你說什麼？''',
  remind:
      'Si ces mots ne vont pas ensemble, réponds seulement : 蛤？你說什麼？ Mais une réponse courte, comme 嗯, 好 ou '
      '我不知道, est claire : réagis, puis finis par une nouvelle question. Écris ensuite sa traduction, en langue '
      'française, pas en anglais ni en pinyin.',
  hear:
      'Transcribe the following speech segment in Taiwanese Mandarin into Traditional Chinese text. '
      'Only output the transcription, with no newlines.',
  correct: '''
Tu corriges les phrases d'un francophone qui apprend le mandarin de Taïwan (caractères traditionnels).
Beaucoup de phrases sont déjà correctes : ne change rien à une phrase correcte, même si une autre tournure est possible.
Vérifie dans l'ordre :
- classificateur : 本 livres, 張 feuilles, billets, 件 vêtements, 條 poissons, 隻 animaux, 輛 véhicules, 杯 boissons, 封 lettres, 棵 arbres ; jamais 個 pour ces noms, jamais un nombre collé au nom ;
- comparaison : A 比 B + adjectif, jamais 很 devant l'adjectif ;
- « ne pas avoir » : 沒有, jamais 不有 ;
- temps et lieu : avant le verbe, jamais en fin de phrase (我昨天買書, 我在家看書) ;
- passé négatif : 沒 + verbe, sans 了.
correction : la phrase entière corrigée, ou recopiée telle quelle si elle est correcte. explication : une ou deux phrases simples en français, sur l'erreur trouvée.''',
  turns: [
    ('他有三狗。', '他有三隻狗。', 'Entre un nombre et un nom, il faut un classificateur : 隻 pour les animaux.'),
    ('這個車是我的。', '這輛車是我的。', 'Le classificateur des véhicules est 輛, pas 個.'),
    ('她在圖書館看書。', '她在圖書館看書。', 'La phrase est correcte.'),
    ('今天比昨天很冷。', '今天比昨天冷。', 'Avec 比, l’adjectif s’emploie seul : on ne met pas 很 devant.'),
    ('他吃了三個蘋果。', '他吃了三個蘋果。', 'La phrase est correcte.'),
    ('我不有時間。', '我沒有時間。', 'La négation de 有 est toujours 沒有, jamais 不有.'),
    ('你的朋友是不是很高？', '你的朋友是不是很高？', 'La phrase est correcte.'),
    ('她學了法文在巴黎去年。', '她去年在巴黎學了法文。', 'Le temps, puis le lieu, se placent avant le verbe, pas à la fin.'),
    ('他沒吃了早餐。', '他沒吃早餐。', 'Après 沒, le verbe ne prend pas 了.'),
    ('我昨天沒去上班，因為我生病了。', '我昨天沒去上班，因為我生病了。', 'La phrase est correcte.'),
  ],
  findError: _manError,
  filter: _manFilter,
);

const korLocal = LocalCourse(
  writing: 'Explique toujours en français. Les mots et exemples coréens, écris-les en hangeul, au style poli en -요.',
  scene: '''
Tu joues {personnage}. La scène se passe {lieu}, en Corée. En face de toi, un francophone débutant en coréen joue l'autre personnage.
Réponds toujours en deux lignes, sans rien d'autre :
1. ta réplique : une seule phrase courte et simple, en hangeul, au style poli en -요, qui répond à ce qu'il vient de dire et fait avancer la scène ;
2. sa traduction en français, jamais en anglais.
S'il pose une question, c'est toi qui sais : réponds-y, en inventant un prix, un chemin ou un nom s'il le faut. Ne répète pas sa question et ne corrige pas ses phrases.''',
  scenes: {
    'Restaurant': (
      place: 'au restaurant coréen',
      role: 'le serveur du restaurant',
      opening: (hanzi: '어서 오세요! 뭐 드릴까요?', roman: 'Eoseo oseyo! Mwo deurilkkayo?', fr: 'Bienvenue ! Que désirez-vous ?'),
    ),
    'Café': (
      place: 'dans un café de Séoul',
      role: 'le serveur du café',
      opening: (
        hanzi: '안녕하세요, 뭐 드시겠어요?',
        roman: 'Annyeonghaseyo, mwo deusigesseoyo?',
        fr: 'Bonjour, que prendrez-vous ?',
      ),
    ),
    'Métro': (
      place: 'dans le métro de Séoul',
      role: 'un passant qui connaît bien le métro',
      opening: (
        hanzi: '안녕하세요, 도와드릴까요?',
        roman: 'Annyeonghaseyo, dowadeurilkkayo?',
        fr: 'Bonjour, je peux vous aider ?',
      ),
    ),
    'Supérette': (
      place: 'dans une supérette',
      role: 'le caissier de la supérette',
      opening: (hanzi: '어서 오세요!', roman: 'Eoseo oseyo!', fr: 'Bienvenue !'),
    ),
    friend: (
      place: 'pendant une première rencontre',
      role: 'un nouvel ami du pays, curieux de tout',
      opening: (
        hanzi: '안녕하세요! 이름이 뭐예요?',
        roman: 'Annyeonghaseyo! Ireumi mwoyeyo?',
        fr: 'Bonjour ! Comment vous appelez-vous ?',
      ),
    ),
    'Médecin': (
      place: 'chez le médecin',
      role: 'le médecin',
      opening: (
        hanzi: '여기 앉으세요. 어디가 아프세요?',
        roman: 'Yeogi anjeuseyo. Eodiga apeuseyo?',
        fr: 'Asseyez-vous ici. Où avez-vous mal ?',
      ),
    ),
  },
  talk: '''
Tu joues {personnage}. La scène se passe {lieu}, en Corée. Tu parles à voix haute avec un francophone débutant en coréen.
Réponds seulement par ta réplique, en une ligne et sans traduction, comme on parle dans la vie de tous les jours : deux ou trois mots pour réagir, puis une seule question courte et simple. En hangeul, au style poli en -요, jamais en -습니다.
Exemples de répliques : 아, 좋아요! 큰 거요, 작은 거요? 정말요? 어디 살아요? 네, 있어요! 또 뭐 드릴까요?
Reste {personnage} : c'est toi qui connais les prix, les chemins et la carte, ne les lui demande jamais.
C'est toi qui mènes la conversation : ta réplique finit toujours par une nouvelle question, jamais une question déjà posée. S'il pose une question, réponds-y d'abord, en inventant un prix, un chemin ou un nom s'il le faut, puis pose la tienne.
Une machine écrit ce qu'il dit et entend parfois mal. Si sa phrase ne veut rien dire, ne devine pas : demande-lui de répéter, par exemple 네? 뭐라고요?''',
  remind:
      'Si cette phrase ne veut rien dire, réponds seulement : 네? 뭐라고요? Sinon, même si elle est courte comme 네 ou '
      '몰라요, réagis, puis finis par une nouvelle question.',
  hear:
      'Transcribe the following speech segment in Korean into Korean text. '
      'Only output the transcription, with no newlines.',
  correct: '''
Tu corriges les phrases d'un francophone qui apprend le coréen.
Beaucoup de phrases sont déjà correctes : ne change rien à une phrase correcte. Tous les niveaux de politesse sont acceptés (-요, -다, familier).
Vérifie dans l'ordre :
- objet : 을 après une consonne finale, 를 après une voyelle ; 좋아하다, 싫어하다, 먹다, 마시다 prennent 을/를, pas 이/가 ;
- lieu : 에서 pour l'endroit d'une action (공부하다, 일하다, 만나다) ; 에 pour être quelque part (있다, 없다) ou y aller, y arriver (가다, 도착하다) ;
- temps : 어제, 지난… demandent le passé (-었-) ; 내일, 다음… le futur ou le présent, jamais le passé ;
- nombres devant un compteur : 한, 두, 세, 네, jamais 하나, 둘, 셋, 넷.
correction : la phrase entière corrigée, ou recopiée telle quelle si elle est correcte. explication : une ou deux phrases simples en français, sur l'erreur trouvée.''',
  turns: [
    ('저는 사과을 샀어요.', '저는 사과를 샀어요.', '사과 finit par une voyelle : la particule d’objet est 를, pas 을.'),
    ('형은 고기가 먹는다.', '형은 고기를 먹는다.', '고기 est l’objet de 먹다 : il prend 를, pas 가.'),
    ('그는 집에 갔다.', '그는 집에 갔다.', 'La phrase est correcte.'),
    ('우리는 공원에 놀았어.', '우리는 공원에서 놀았어.', 'Le lieu d’une action (놀다) prend 에서, pas 에.'),
    ('나는 의자에 앉았어.', '나는 의자에 앉았어.', 'La phrase est correcte.'),
    ('고양이가 방에서 있습니다.', '고양이가 방에 있습니다.', 'Avec 있다, le lieu prend 에, pas 에서.'),
    ('어제 영화를 볼 거야.', '어제 영화를 봤어.', '어제 (hier) demande le passé : 봤어.'),
    ('주말에 뭐 해요?', '주말에 뭐 해요?', 'La phrase est correcte.'),
    ('내일 비가 왔다.', '내일 비가 올 것이다.', '내일 (demain) demande le futur, pas le passé.'),
    ('물 하나 잔 줘.', '물 한 잔 줘.', 'Devant un compteur (잔), 하나 devient 한.'),
    ('동생은 음악을 듣습니다.', '동생은 음악을 듣습니다.', 'La phrase est correcte.'),
  ],
  findError: _korError,
  filter: _korFilter,
  translates: false, // 카드로 계산해 주세요 became « je peux payer par carte »
);
