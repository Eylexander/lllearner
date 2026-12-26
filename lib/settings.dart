import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:share_plus/share_plus.dart';

import 'audio.dart';
import 'course.dart';
import 'packs.dart';
import 'store.dart';
import 'theme.dart';

/// Whether the platform provides wallpaper colors (Android 12+); set by the app.
bool dynamicColorAvailable = false;

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  static Future<void> open(BuildContext context) =>
      Navigator.push(context, MaterialPageRoute(builder: (_) => const SettingsPage()));

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Réglages')),
    body: ListenableBuilder(
      listenable: store,
      builder: (context, _) {
        final cs = Theme.of(context).colorScheme;
        final tt = Theme.of(context).textTheme;
        final palette = context.palette;
        Widget header(String s) => Padding(
          padding: const EdgeInsets.fromLTRB(20, 24, 20, 8),
          child: Text(s, style: tt.titleSmall?.copyWith(color: cs.primary)),
        );
        return ListView(
          padding: const EdgeInsets.only(bottom: 32),
          children: [
            header('Apprentissage'),
            const ListTile(title: Text('Objectif quotidien'), subtitle: Text('Nouveaux mots à apprendre chaque jour')),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: GoalPicker(value: store.dailyGoal, onChanged: (n) => store.set(() => store.dailyGoal = n)),
            ),
            if (store.course.hasZhuyin) ...[
              const ListTile(title: Text('Prononciation affichée')),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                child: SegmentedButton<Pron>(
                  segments: const [
                    ButtonSegment(value: Pron.pinyin, label: Text('Pinyin')),
                    ButtonSegment(value: Pron.zhuyin, label: Text('Zhuyin')),
                    ButtonSegment(value: Pron.both, label: Text('Les deux')),
                  ],
                  selected: {store.pron},
                  onSelectionChanged: (s) => store.set(() => store.pron = s.first),
                ),
              ),
              const SizedBox(height: 8),
            ],
            if (store.course.hasTones)
              SwitchListTile(
                title: const Text('Couleurs des tons'),
                subtitle: Row(
                  children: [
                    for (final (i, s) in ['1er', '2e', '3e', '4e', 'neutre'].indexed) ...[
                      Text(
                        s,
                        style: TextStyle(color: palette.tones[i], fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(width: 10),
                    ],
                  ],
                ),
                value: store.toneColors,
                onChanged: (v) => store.set(() => store.toneColors = v),
              ),
            SwitchListTile(
              title: const Text('Aide à la prononciation'),
              subtitle: Text('Afficher la prononciation (${store.course.romanization}) dans les exercices'),
              value: store.hints,
              onChanged: (v) => store.set(() => store.hints = v),
            ),
            header('Voix'),
            ListTile(
              title: const Text('Vitesse'),
              subtitle: Slider(
                value: store.speechRate,
                min: 0.2,
                max: 0.6,
                divisions: 8,
                label: store.speechRate < 0.35
                    ? 'Lente'
                    : store.speechRate < 0.47
                    ? 'Normale'
                    : 'Rapide',
                onChanged: (v) => store.set(() => store.speechRate = v),
                onChangeEnd: (_) => speak(store.course.greetings.first.$1),
              ),
            ),
            const _VoiceTile(),
            ListTile(
              leading: const Icon(Icons.tune),
              title: const Text('Choisir la voix'),
              subtitle: Text(store.voice?['name'] ?? 'Voix par défaut du téléphone'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _showVoices(context),
            ),
            header('Assistant'),
            ListTile(
              leading: const Icon(Icons.key),
              title: const Text('Clé API Claude'),
              subtitle: Text(
                store.apiKey.isEmpty
                    ? 'Aucune : l’assistant est l’app Claude, ou le paquet hors ligne s’il est installé'
                    : '…${store.apiKey.substring(store.apiKey.length - 4)} · l’assistant répond dans LLLearner',
              ),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => _editKey(context),
            ),
            header('Rappel'),
            SwitchListTile(
              secondary: const Icon(Icons.notifications_outlined),
              title: const Text('Rappel quotidien'),
              subtitle: Text(
                store.reminder
                    ? 'Chaque jour à ${_time(store.reminderAt)}, puis jusqu’à 3 relances toutes les 1 h 30 tant que '
                          'vous n’avez pas pratiqué'
                    : 'Une notification pour ne pas oublier vos révisions',
              ),
              value: store.reminder,
              onChanged: (v) {
                store.set(() => store.reminder = v);
                syncReminder(ask: v);
              },
            ),
            ListTile(
              enabled: store.reminder,
              leading: const Icon(Icons.schedule),
              title: const Text('Heure du rappel'),
              trailing: Text(_time(store.reminderAt), style: tt.titleMedium),
              onTap: () async {
                final t = await showTimePicker(
                  context: context,
                  initialTime: TimeOfDay(hour: store.reminderAt ~/ 60, minute: store.reminderAt % 60),
                  builder: (context, child) =>
                      MediaQuery(data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true), child: child!),
                );
                if (t == null) return;
                store.set(() => store.reminderAt = t.hour * 60 + t.minute);
                syncReminder();
              },
            ),
            header('Apparence'),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: SegmentedButton<ThemeMode>(
                segments: const [
                  ButtonSegment(value: ThemeMode.system, icon: Icon(Icons.brightness_auto), label: Text('Système')),
                  ButtonSegment(value: ThemeMode.light, icon: Icon(Icons.light_mode), label: Text('Clair')),
                  ButtonSegment(value: ThemeMode.dark, icon: Icon(Icons.dark_mode), label: Text('Sombre')),
                ],
                selected: {store.themeMode},
                onSelectionChanged: (s) => store.set(() => store.themeMode = s.first, appearance: true),
              ),
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              title: const Text('Couleurs du fond d’écran'),
              subtitle: Text(
                dynamicColorAvailable
                    ? 'Material You : l’app suit les couleurs du système'
                    : 'Nécessite Android 12 ou plus',
              ),
              value: store.dynamicColor && dynamicColorAvailable,
              onChanged: dynamicColorAvailable
                  ? (v) => store.set(() => store.dynamicColor = v, appearance: true)
                  : null,
            ),
            AnimatedOpacity(
              duration: const Duration(milliseconds: 200),
              opacity: store.dynamicColor && dynamicColorAvailable ? 0.38 : 1,
              child: IgnorePointer(
                ignoring: store.dynamicColor && dynamicColorAvailable,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 4, 20, 0),
                  child: Wrap(
                    spacing: 12,
                    runSpacing: 12,
                    children: [
                      for (final (i, s) in seeds.indexed)
                        Tooltip(
                          message: s.name,
                          child: InkWell(
                            customBorder: const CircleBorder(),
                            onTap: () => store.set(() => store.seed = i, appearance: true),
                            child: CircleAvatar(
                              radius: 22,
                              backgroundColor: ColorScheme.fromSeed(
                                seedColor: s.color,
                                brightness: cs.brightness,
                              ).primary,
                              child: store.seed == i
                                  ? Icon(
                                      Icons.check,
                                      color: ColorScheme.fromSeed(
                                        seedColor: s.color,
                                        brightness: cs.brightness,
                                      ).onPrimary,
                                    )
                                  : null,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            header('Données'),
            ListTile(
              leading: const Icon(Icons.download_outlined),
              title: const Text('Paquets à télécharger'),
              subtitle: const Text('Contenus facultatifs, comme l’assistant hors ligne'),
              trailing: const Icon(Icons.chevron_right),
              onTap: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const PacksPage())),
            ),
            ListTile(
              leading: const Icon(Icons.save_alt),
              title: const Text('Exporter ma progression'),
              subtitle: const Text('Un fichier avec vos révisions, vos mots ajoutés et vos réglages, sans la clé API'),
              onTap: _export,
            ),
            ListTile(
              leading: const Icon(Icons.restore),
              title: const Text('Importer une sauvegarde'),
              subtitle: const Text('Remplace la progression de ce téléphone'),
              onTap: () => _import(context),
            ),
            header('À propos'),
            ListTile(
              title: const Text('Sources et licences'),
              subtitle: Text(
                '${[for (final c in courses) '${c.name} : ${c.sources}.'].join(' ')} '
                'Code source : github.com/Eylexander/LLLearner.',
              ),
              isThreeLine: true,
              onTap: () => showLicensePage(context: context, applicationName: 'LLLearner'),
            ),
          ],
        );
      },
    ),
  );
}

void _notify(String message) => messenger.currentState
  ?..hideCurrentSnackBar()
  ..showSnackBar(SnackBar(content: Text(message)));

Future<void> _export() async {
  try {
    final file = XFile.fromData(utf8.encode(store.backup()), mimeType: 'application/json');
    final name = 'LLLearner-${DateTime.now().toIso8601String().substring(0, 10)}.json';
    await SharePlus.instance.share(ShareParams(files: [file], fileNameOverrides: [name]));
  } catch (e) {
    debugPrint('$e');
    _notify('Export impossible : vérifiez l’espace libre du téléphone');
  }
}

Future<void> _import(BuildContext context) async {
  try {
    final bytes = await android.invokeMethod<Uint8List>('pickFile');
    if (bytes == null) return;
    final backup = Store.parseBackup(bytes);
    if (!context.mounted) return;
    String words(int learned, int imported) =>
        '$learned mot${learned > 1 ? 's' : ''} appris et $imported ajouté${imported > 1 ? 's' : ''}';
    final now = store.counts;
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        scrollable: true,
        title: const Text('Remplacer votre progression ?'),
        content: Text(
          'Sur ce téléphone : ${words(now.learned, now.imported)}.\n'
          'Dans la sauvegarde du ${MaterialLocalizations.of(context).formatCompactDate(backup.date)} : '
          '${words(backup.progress.length, backup.imported.length)}.\n\n'
          'Révisions, mots ajoutés, série et réglages seront remplacés, dans tous les cours. '
          'La clé API Claude ne change pas.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Annuler')),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: const Text('Remplacer')),
        ],
      ),
    );
    if (ok != true) return;
    store.restore(backup);
    syncReminder(ask: true);
    _notify('Sauvegarde importée');
  } on String catch (e) {
    _notify(e);
  } on PlatformException {
    _notify('Impossible de lire ce fichier');
  } catch (e) {
    debugPrint('$e');
    _notify('Import impossible : votre progression n’a pas changé');
  }
}

String _time(int minutes) => '${minutes ~/ 60}:${(minutes % 60).toString().padLeft(2, '0')}';

/// The course language's voices on the phone: Google's Taiwan voices differ, some handle tones
/// better. Picking one reads a sample, so they can be compared.
void _showVoices(BuildContext context) {
  final sample = store.course.sentenceHint.split(' / ').first;
  void pick(Map<String, String>? v) {
    store.set(() => store.voice = v == null ? null : {'name': v['name']!, 'locale': v['locale']!});
    speakWithPhone(sample);
  }

  showModalBottomSheet(
    context: context,
    isScrollControlled: true,
    builder: (context) => FutureBuilder(
      future: courseVoices(),
      builder: (context, snap) => ListenableBuilder(
        listenable: store,
        builder: (context, _) {
          final cs = Theme.of(context).colorScheme;
          final voices = snap.data ?? const [];
          Widget tile(String title, String subtitle, Map<String, String>? v, {bool enabled = true}) {
            final selected = store.voice?['name'] == v?['name'];
            return ListTile(
              enabled: enabled,
              title: Text(title),
              subtitle: Text(subtitle),
              trailing: selected ? Icon(Icons.check_circle, color: cs.primary) : null,
              selected: selected,
              onTap: () => pick(v),
            );
          }

          return ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.8),
            child: ListView(
              shrinkWrap: true,
              padding: const EdgeInsets.only(bottom: 24),
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 0, 24, 4),
                  child: Text('Voix ${store.course.voiceName}', style: Theme.of(context).textTheme.titleLarge),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(24, 0, 24, 8),
                  child: Text(
                    'Touchez une voix pour l’écouter : certaines rendent mieux '
                    '${store.course.hasTones ? 'les tons' : 'la prononciation'} que d’autres.',
                    style: TextStyle(color: cs.onSurfaceVariant),
                  ),
                ),
                tile('Par défaut', 'Celle des réglages de synthèse vocale', null),
                if (snap.connectionState != ConnectionState.done)
                  const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(child: CircularProgressIndicator()),
                  ),
                for (final (i, v) in voices.indexed)
                  tile(
                    'Voix ${i + 1}',
                    [
                      v['name']!,
                      if (isOnline(v)) 'en ligne',
                      if (isMissing(v)) 'à télécharger dans les réglages de synthèse vocale',
                    ].join(' · '),
                    v,
                    enabled: !isMissing(v),
                  ),
              ],
            ),
          );
        },
      ),
    ),
  );
}

/// The daily goal: casual to intense.
class GoalPicker extends StatelessWidget {
  const GoalPicker({super.key, required this.value, required this.onChanged});
  final int value;
  final ValueChanged<int> onChanged;

  static const goals = [(5, 'Détente'), (10, 'Régulier'), (20, 'Sérieux'), (30, 'Intense')];

  @override
  Widget build(BuildContext context) => SegmentedButton<int>(
    showSelectedIcon: false,
    segments: [
      for (final (n, label) in goals)
        ButtonSegment(
          value: n,
          label: Column(
            children: [
              Text('$n', style: const TextStyle(fontWeight: FontWeight.w700)),
              Text(label, style: Theme.of(context).textTheme.labelSmall),
            ],
          ),
        ),
    ],
    selected: {value},
    onSelectionChanged: (s) => onChanged(s.first),
    style: const ButtonStyle(padding: WidgetStatePropertyAll(EdgeInsets.symmetric(vertical: 8))),
  );
}

/// Whether the phone can speak the course language, with a way to install a voice.
class _VoiceTile extends StatelessWidget {
  const _VoiceTile();

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: voiceInstalled(),
    builder: (context, snap) {
      final palette = context.palette;
      final ok = snap.data;
      return ListTile(
        leading: Icon(
          ok == false ? Icons.warning_amber : Icons.record_voice_over_outlined,
          color: ok == false ? palette.warning.color : null,
        ),
        title: Text(
          ok == null
              ? 'Voix ${store.course.voiceName}…'
              : ok
              ? 'Voix ${store.course.voiceName} installée'
              : 'Voix ${store.course.voiceName} introuvable',
        ),
        subtitle: Text(
          ok == false
              ? 'Installez la voix « ${store.course.voice} » dans les réglages de synthèse vocale'
              : 'Touchez pour écouter, réglages de synthèse vocale',
        ),
        onTap: ok == false ? openTtsSettings : () => speakWithPhone(store.course.greetings.first.$1),
        onLongPress: openTtsSettings,
        trailing: IconButton(
          tooltip: 'Réglages de synthèse vocale',
          icon: const Icon(Icons.open_in_new),
          onPressed: openTtsSettings,
        ),
      );
    },
  );
}

/// A key from console.anthropic.com (billed per use). Subscription tokens from `claude setup-token`
/// are refused: Anthropic allows them only in Claude Code and its own apps.
Future<void> _editKey(BuildContext context) async {
  final field = TextEditingController(text: store.apiKey);
  String? error;
  final key = await showDialog<String>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: const Text('Clé API Claude'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Créez une clé sur console.anthropic.com (facturée à l’usage, quelques centimes par leçon). '
              'Elle reste sur ce téléphone. Laissez vide pour utiliser l’app Claude.',
            ),
            const SizedBox(height: 12),
            TextField(
              controller: field,
              obscureText: true,
              autocorrect: false,
              decoration: InputDecoration(hintText: 'sk-ant-api…', errorText: error, errorMaxLines: 4),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Annuler')),
          FilledButton(
            onPressed: () {
              final k = field.text.trim();
              if (k.startsWith('sk-ant-oat')) {
                setState(
                  () => error =
                      'C’est un jeton d’abonnement (claude setup-token) : Anthropic ne permet de l’utiliser que dans '
                      'Claude Code. Il faut une clé API de la console.',
                );
              } else if (k.isNotEmpty && !k.startsWith('sk-ant-')) {
                setState(() => error = 'Ce n’est pas une clé Claude (elle commence par sk-ant-api).');
              } else {
                Navigator.pop(context, k);
              }
            },
            child: const Text('Enregistrer'),
          ),
        ],
      ),
    ),
  );
  if (key != null) await store.setApiKey(key);
}
