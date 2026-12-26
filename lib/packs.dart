import 'dart:async';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:sqlite3/sqlite3.dart' hide Row;

import 'audio.dart' show android;

/// voice: a SQLite file, clips(key TEXT PRIMARY KEY, ogg BLOB), key 'man:你好', mono Ogg Opus.
/// model: the language model of the local assistant (local.dart), a .litertlm file.
enum PackKind { voice, model }

/// An optional file the learner can download. A new [version] is offered as an update.
class Pack {
  const Pack({
    required this.id,
    required this.version,
    required this.title,
    required this.description,
    required this.url,
    required this.bytes,
    required this.sha256,
    required this.credits,
    required this.kind,
  });

  final String id, title, description, url, sha256, credits;
  final int version, bytes;
  final PackKind kind;
}

/// One entry per published file, with its real size and hash.
const catalog = [
  Pack(
    id: 'assistant',
    version: 1,
    title: 'Assistant hors ligne',
    description:
        'Jeux de rôle, à l’écrit ou à voix haute, fautes fréquentes et explication des mots, sur le téléphone, sans '
        'Internet ni compte. Il se trompe plus souvent que Claude, qui reste proposé. Prévoyez 3,4 Go d’espace libre.',
    // Pinned to a commit: the file behind this address can't change.
    url:
        'https://huggingface.co/litert-community/gemma-4-E2B-it-litert-lm/resolve/'
        'c6a1202a829ddd234650c1adaebfa7215c935c8b/gemma-4-E2B-it.litertlm',
    bytes: 2481831936,
    sha256: '3bbd6af6e175fec302cf1a0ebbbf13a0dd15a446215e20abec980042d9f27415',
    credits: 'Gemma 4 E2B, Google, licence Apache 2.0',
    kind: PackKind.model,
  ),
];

/// Why a phone can't run a language model, or null. Below Android 9 the engine's library doesn't load.
String? modelBlocked({required int api, required String abi, required int ram}) {
  if (api < 28) return 'Indisponible sur ce téléphone : il faut Android 9 ou plus récent.';
  if (abi != 'arm64-v8a' && abi != 'x86_64') {
    return 'Indisponible sur ce téléphone : son processeur n’est pas compatible.';
  }
  // Phones sold with 6 GB report a little less.
  if (ram < 5000000000) return 'Indisponible sur ce téléphone : il faut au moins 6 Go de mémoire vive.';
  return null;
}

Packs packs = Packs(catalog); // replaced by tests

/// A running download.
class _Job {
  final http = HttpClient()
    ..connectionTimeout = const Duration(seconds: 20)
    ..autoUncompress = false; // no gzip: ranges and sizes count the file's own bytes
  bool verifying = false, cancelled = false;
}

/// The packs on the phone, in noBackupFilesDir/packs (Android's backup stops for the whole app over
/// 25 MB): `<id>-<version>.part` while downloading, `.pack` once its size and hash are checked. The
/// file names are the only record of what's installed.
// shortcut: downloads run only while the app does, then resume; WorkManager if packs of several GB never finish.
class Packs extends ChangeNotifier {
  Packs(this.catalog);

  final List<Pack> catalog;
  late final Directory _dir;
  final _installed = <String, int>{}; // id → version
  final _voices = <String, Database>{};
  final _jobs = <String, _Job>{};
  final _errors = <String, String>{};
  String? _modelBlocked = 'Indisponible sur ce téléphone.';

  /// Why the pack isn't offered on this phone, if it isn't.
  String? blocked(Pack p) => p.kind == PackKind.model ? _modelBlocked : null;

  /// The installed language model's file.
  String? get model {
    for (final p in catalog) {
      if (_installed[p.id] case final v? when p.kind == PackKind.model && _modelBlocked == null) {
        return _file(p.id, v, 'pack').path;
      }
    }
    return null;
  }

  /// The language model to suggest: this phone can run it, and has none.
  Pack? get offered =>
      model == null && _modelBlocked == null ? catalog.where((p) => p.kind == PackKind.model).firstOrNull : null;

  int? installed(Pack p) => _installed[p.id];
  String? error(Pack p) => _errors[p.id];
  bool running(Pack p) => _jobs.containsKey(p.id);
  bool verifying(Pack p) => _jobs[p.id]?.verifying ?? false;

  /// Bytes of an unfinished download.
  int partial(Pack p) {
    final part = _file(p.id, p.version, 'part');
    return part.existsSync() ? part.lengthSync() : 0;
  }

  File _file(String id, int version, String ext) => File('${_dir.path}/$id-$version.$ext');

  /// Finds the installed packs, and removes what the catalogue no longer offers: the page couldn't
  /// show it. [dir] is for tests.
  Future<void> load({String? dir}) async {
    _dir = Directory('${dir ?? await android.invokeMethod<String>('noBackupDir')}/packs');
    final device = await android.invokeMapMethod<String, Object?>('device');
    if (device case {'api': final int api, 'abi': final String abi, 'ram': final int ram}) {
      _modelBlocked = modelBlocked(api: api, abi: abi, ram: ram);
    }
    if (!_dir.existsSync()) return notifyListeners();
    for (final f in _dir.listSync().whereType<File>()) {
      final m = RegExp(r'^(.+)-(\d+)\.(part|pack)$').firstMatch(f.uri.pathSegments.last);
      final pack = catalog.where((p) => p.id == m?[1]).firstOrNull;
      final version = int.parse(m?[2] ?? '0');
      if (pack == null || (m![3] == 'part' && version != pack.version)) {
        f.deleteSync();
        _deleteCache(f);
      } else if (m[3] == 'pack') {
        _use(pack, version);
      }
    }
    notifyListeners();
  }

  /// Switches to this version, the newest, and removes the other one.
  void _use(Pack p, int version) {
    final old = _installed[p.id];
    if (old != null && old > version) return _delete(p, version);
    _voices.remove(p.id)?.close();
    _installed[p.id] = version;
    if (p.kind == PackKind.voice) {
      _voices[p.id] = sqlite3.open(_file(p.id, version, 'pack').path, mode: OpenMode.readOnly);
    }
    if (old != null && old != version) _delete(p, old);
  }

  void _delete(Pack p, int version) => _deleteCache(_file(p.id, version, 'pack')..deleteSync());

  /// What the model's engine keeps to load faster (local.dart).
  void _deleteCache(File pack) {
    final cache = Directory('${pack.path}.cache');
    if (cache.existsSync()) cache.deleteSync(recursive: true);
  }

  /// The recording of a text ('man:你好'), if an installed voice pack has it.
  Uint8List? clip(String key) {
    for (final db in _voices.values) {
      try {
        final row = db.select('SELECT ogg FROM clips WHERE key = ?', [key]).firstOrNull;
        if (row != null) return row['ogg'];
      } on SqliteException catch (e) {
        debugPrint('$e');
      }
    }
    return null;
  }

  void delete(Pack p) {
    _voices.remove(p.id)?.close(); // first: deleting an open file frees no space
    final version = _installed.remove(p.id);
    if (version != null) _delete(p, version);
    notifyListeners();
  }

  /// Gives up a download, running or not, and frees its space.
  void cancel(Pack p) {
    if (_jobs[p.id] case final job?) {
      job
        ..cancelled = true
        ..http.close(force: true); // install() removes the file once it's done with it
    } else {
      _file(p.id, p.version, 'part').deleteSync();
    }
    _errors.remove(p.id);
    notifyListeners();
  }

  /// Downloads (from where it stopped), checks, then switches to the pack. Failures end up in [error].
  Future<void> install(Pack p) async {
    if (running(p)) return;
    final job = _jobs[p.id] = _Job();
    _errors.remove(p.id);
    notifyListeners();
    final part = _file(p.id, p.version, 'part');
    try {
      _dir.createSync(recursive: true);
      await _download(p, part, job);
      job.verifying = true;
      notifyListeners();
      final hash = await _sha256(part.path);
      if (!job.cancelled) {
        if (hash != p.sha256) {
          part.deleteSync();
          throw 'Fichier reçu incorrect : il a été supprimé, réessayez';
        }
        part.renameSync(_file(p.id, p.version, 'pack').path);
        _use(p, p.version);
      }
    } on FileSystemException catch (e) {
      _errors[p.id] =
          e.osError?.errorCode ==
              28 // ENOSPC
          ? 'Espace insuffisant : libérez de la place, puis reprenez'
          : 'Impossible d’enregistrer le fichier sur le téléphone';
    } on IOException {
      _errors[p.id] = 'Connexion impossible ou interrompue : vérifiez votre accès à Internet, puis reprenez';
    } on TimeoutException {
      _errors[p.id] = 'Le serveur ne répond plus : reprenez dans quelques instants';
    } on String catch (e) {
      _errors[p.id] = e;
    } finally {
      job.http.close(force: true);
      _jobs.remove(p.id);
      if (job.cancelled) {
        _errors.remove(p.id);
        if (part.existsSync()) part.deleteSync();
      }
      notifyListeners();
    }
  }

  Future<void> _download(Pack p, File part, _Job job) async {
    var have = part.existsSync() ? part.lengthSync() : 0;
    if (have == p.bytes) return; // stopped during the check
    if (have > p.bytes) have = 0;
    final free = await android.invokeMethod<int>('freeBytes') ?? 0;
    // A margin for the app's own database, and what the model's engine writes at its first use (788 MB for 2.5 GB).
    final missing = p.bytes - have + 50000000 + (p.kind == PackKind.model ? p.bytes ~/ 3 : 0) - free;
    if (missing > 0) throw 'Espace insuffisant : libérez encore ${formatBytes(missing)}';

    Future<HttpClientResponse> get() async {
      if (job.cancelled) throw const HttpException('cancelled'); // the client is closed
      final req = await job.http.getUrl(Uri.parse(p.url));
      if (have > 0) req.headers.set(HttpHeaders.rangeHeader, 'bytes=$have-');
      return req.close().timeout(const Duration(seconds: 30));
    }

    var res = await get();
    final resumed = res.headers.value(HttpHeaders.contentRangeHeader)?.startsWith('bytes $have-') ?? false;
    if (have > 0 && (res.statusCode == 416 || res.statusCode == 206 && !resumed)) {
      have = 0;
      res = await get();
    }
    if (res.statusCode == 200) {
      have = 0; // the whole file, even if a range was asked
    } else if (res.statusCode != 206 || have == 0) {
      throw 'Le serveur refuse le téléchargement (erreur ${res.statusCode}) : réessayez plus tard';
    }
    final out = await part.open(mode: have == 0 ? FileMode.write : FileMode.append);
    try {
      await for (final chunk in res.timeout(const Duration(seconds: 30))) {
        have += chunk.length;
        if (have > p.bytes) break;
        await out.writeFrom(chunk);
        notifyListeners();
      }
    } finally {
      await out.close();
    }
    if (have < p.bytes) throw const HttpException('cut short');
    if (have > p.bytes) {
      part.deleteSync();
      throw 'Fichier reçu incorrect : il a été supprimé, réessayez';
    }
  }

  /// In an isolate, without holding the file in memory.
  static Future<String> _sha256(String path) =>
      Isolate.run(() async => '${await sha256.bind(File(path).openRead()).first}');

  @override
  void dispose() {
    for (final db in _voices.values) {
      db.close();
    }
    super.dispose();
  }
}

/// 312 400 000 → '312 Mo', 2 480 000 000 → '2,5 Go'.
String formatBytes(int n) => n >= 1000000000
    ? '${(n / 1e9).toStringAsFixed(1).replaceFirst('.', ',')}\u00a0Go'
    : n >= 1000000
    ? '${(n / 1e6).round()}\u00a0Mo'
    : '${(n / 1e3).ceil()}\u00a0ko';

/// The optional packs: nothing is downloaded until the learner asks for it here.
class PacksPage extends StatelessWidget {
  const PacksPage({super.key});

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Paquets')),
    body: ListenableBuilder(
      listenable: packs,
      builder: (context, _) {
        final cs = Theme.of(context).colorScheme;
        final tt = Theme.of(context).textTheme;
        if (packs.catalog.isEmpty) {
          return Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(32),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.inventory_2_outlined, size: 48, color: cs.onSurfaceVariant),
                  const SizedBox(height: 16),
                  Text('Aucun paquet disponible pour l’instant', style: tt.titleMedium, textAlign: TextAlign.center),
                  const SizedBox(height: 8),
                  Text(
                    'Ils apparaîtront ici avec une mise à jour de l’app. Rien ne se télécharge sans votre accord.',
                    style: TextStyle(color: cs.onSurfaceVariant),
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
          );
        }
        return ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          children: [
            Text(
              'Rien ne se télécharge sans votre accord. Préférez le Wi-Fi pour les gros fichiers, et gardez l’app '
              'ouverte : un téléchargement interrompu reprend où il s’est arrêté.',
              style: TextStyle(color: cs.onSurfaceVariant),
            ),
            const SizedBox(height: 8),
            for (final p in packs.catalog) Padding(padding: const EdgeInsets.only(bottom: 12), child: _PackCard(p)),
          ],
        );
      },
    ),
  );
}

Future<void> _confirm(
  BuildContext context, {
  required String title,
  required String text,
  required String no,
  required String yes,
  required VoidCallback then,
}) async {
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      scrollable: true,
      title: Text(title),
      content: Text(text),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: Text(no)),
        FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(yes)),
      ],
    ),
  );
  if (ok == true) then();
}

class _PackCard extends StatelessWidget {
  const _PackCard(this.pack);
  final Pack pack;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final tt = Theme.of(context).textTheme;
    final size = formatBytes(pack.bytes);
    final installed = packs.installed(pack), error = packs.error(pack);
    final running = packs.running(pack), verifying = packs.verifying(pack);
    final partial = packs.partial(pack), blocked = packs.blocked(pack);
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(pack.title, style: tt.titleMedium),
            const SizedBox(height: 4),
            Text(pack.description),
            const SizedBox(height: 4),
            Text('$size · ${pack.credits}', style: tt.bodySmall?.copyWith(color: cs.onSurfaceVariant)),
            if (installed != null && !running)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Row(
                  children: [
                    Icon(Icons.check_circle, size: 20, color: cs.primary),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(pack.kind == PackKind.model ? 'Installé : ouvrez l’onglet Assistant' : 'Installé'),
                    ),
                  ],
                ),
              ),
            if (running) ...[
              const SizedBox(height: 12),
              LinearProgressIndicator(value: verifying ? null : partial / pack.bytes),
              const SizedBox(height: 4),
              Text(
                verifying ? 'Vérification…' : '${partial * 100 ~/ pack.bytes} % · ${formatBytes(partial)} sur $size',
                style: tt.bodySmall,
              ),
            ],
            if (error != null)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Semantics(
                  liveRegion: true,
                  child: Text(error, style: TextStyle(color: cs.error)),
                ),
              ),
            if (blocked != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(blocked)),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                if (!running && installed != pack.version && blocked == null)
                  FilledButton(
                    onPressed: () => packs.install(pack),
                    child: Text(
                      partial > 0
                          ? 'Reprendre (${formatBytes(partial)} sur $size)'
                          : installed == null
                          ? 'Télécharger ($size)'
                          : 'Mettre à jour ($size)',
                    ),
                  ),
                if (running || partial > 0)
                  TextButton(
                    onPressed: () => _confirm(
                      context,
                      title: 'Annuler le téléchargement ?',
                      text: 'Ce qui est déjà téléchargé (${formatBytes(partial)}) sera effacé.',
                      no: 'Continuer',
                      yes: 'Effacer',
                      then: () {
                        // It may have ended meanwhile.
                        if (packs.running(pack) || packs.partial(pack) > 0) packs.cancel(pack);
                      },
                    ),
                    child: const Text('Annuler le téléchargement'),
                  ),
                if (!running && installed != null)
                  TextButton(
                    onPressed: () => _confirm(
                      context,
                      title: 'Supprimer « ${pack.title} » ?',
                      text: 'Pour le retrouver, il faudra retélécharger $size.',
                      no: 'Garder',
                      yes: 'Supprimer',
                      then: () => packs.delete(pack),
                    ),
                    child: const Text('Supprimer'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
