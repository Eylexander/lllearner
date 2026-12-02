import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';

import 'store.dart';

// The phone's text-to-speech, and the app's Android channel (MainActivity.kt, Reminder.kt).

final tts = FlutterTts();

/// Speaks with the phone's voice for the course language.
Future<void> speak(String text, {bool slow = false}) async {
  try {
    // Set per call: flutter_tts resets the language to the system default when its engine
    // finishes initializing, so a setLanguage at startup ends up French.
    await tts.setLanguage(store.course.tts);
    if (store.voice case final v?) await tts.setVoice(v);
    await tts.setSpeechRate(slow ? store.speechRate * 0.55 : store.speechRate);
    if (await tts.speak(text) != 1) throw Exception();
  } catch (_) {
    messenger.currentState
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text('Voix ${store.course.native} indisponible'),
          action: SnackBarAction(label: 'Réglages', onPressed: openTtsSettings),
        ),
      );
  }
}

Future<void> play(Word w, {bool slow = false}) => speak(w.hanzi, slow: slow);

/// Whether the phone has a voice for the course language installed.
Future<bool> voiceInstalled() async {
  try {
    if (await tts.isLanguageAvailable(store.course.tts) != true) return false;
    if (!Platform.isAndroid) return true;
    // Not tts.isLanguageInstalled: it only checks the first offline voice tagged exactly zh-TW, and
    // Google TTS lists a placeholder first ('zh-TW-language', always notInstalled) before the real
    // voices (cmn-tw-x-ctc-local…). Say no only when none of the offline voices is downloaded.
    final voices = await courseVoices();
    return voices.isEmpty || voices.any((v) => !isOnline(v) && !isMissing(v));
  } catch (_) {
    return false;
  }
}

/// The phone's voices for the course language, by name, without Google's placeholder.
Future<List<Map<String, String>>> courseVoices() async {
  try {
    return [
      for (final v in await tts.getVoices as List? ?? const [])
        if (v is Map && _speaks('${v['locale']}', store.course.tts) && !'${v['name']}'.endsWith('-language'))
          {for (final e in v.entries) '${e.key}': '${e.value}'},
    ]..sort((a, b) => '${a['name']}'.compareTo('${b['name']}'));
  } catch (_) {
    return [];
  }
}

bool isOnline(Map<String, String> voice) => voice['network_required'] == '1';
bool isMissing(Map<String, String> voice) => '${voice['features']}'.contains('notInstalled');

/// Whether a voice's locale is the language and region of [tag] (zh-TW matches cmn_TW, zh-Hant-TW).
bool _speaks(String locale, String tag) {
  const alias = {'cmn': 'zh', 'zho': 'zh', 'chi': 'zh', 'kor': 'ko'};
  final v = locale.toLowerCase().replaceAll('_', '-').split('-'), t = tag.toLowerCase().split('-');
  return (alias[v.first] ?? v.first) == t.first && (t.length < 2 || v.skip(1).contains(t[1]));
}

const android = MethodChannel('lllearner/android');

/// Schedules or cancels the daily reminder (Reminder.kt). Called at each launch too, since
/// Android drops alarms when the app is updated or force-stopped. [ask]: request the
/// notification permission (Android 13+).
Future<void> syncReminder({bool ask = false}) => android
    .invokeMethod('setReminder', {'on': store.reminder, 'minutes': store.reminderAt, 'db': store.userDb, 'ask': ask})
    .catchError((_) => null);

/// Android's text-to-speech settings, where voices are installed.
Future<void> openTtsSettings() => android.invokeMethod('openTtsSettings').catchError((_) => null);
