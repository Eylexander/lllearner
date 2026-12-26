import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';

import 'packs.dart';
import 'store.dart';

// The phone's text-to-speech, the voice packs' clips, the microphone, and the app's Android channel (MainActivity.kt, Reminder.kt).

final tts = FlutterTts();

int _turn = 0; // changed by every speak and stop, so a call overtaken while starting stays silent

/// Speaks with a voice pack if one has this exact text, else with the phone's voice.
Future<void> speak(String text, {bool slow = false}) async {
  final ogg = packs.clip('${store.course.id}:$text');
  if (ogg == null) {
    await speakWithPhone(text, slow: slow);
    return;
  }
  stopSpeech();
  final turn = _turn;
  try {
    final speed = _rate(slow) / Store.normalRate;
    if (await android.invokeMethod<bool>('playClip', {'ogg': ogg, 'speed': speed}) == true) return;
  } on PlatformException catch (e) {
    debugPrint('$e');
  }
  if (turn == _turn) await speakWithPhone(text, slow: slow);
}

double _rate(bool slow) => slow ? store.speechRate * 0.55 : store.speechRate;

/// Stops the phone's voice and the clip being played.
Future<void> stopSpeech() async {
  _turn++;
  try {
    await Future.wait([tts.stop(), android.invokeMethod('stopClip')]);
  } catch (e) {
    debugPrint('$e');
  }
}

/// Speaks with the phone's voice for the course language. False if it can't.
Future<bool> speakWithPhone(String text, {bool slow = false}) async {
  stopSpeech();
  final turn = _turn;
  try {
    // Set per call: flutter_tts resets the language to the system default when its engine
    // finishes initializing, so a setLanguage at startup ends up French.
    if (await tts.setLanguage(store.course.tts) != 1 && Platform.isAndroid) {
      // Not installed, or Android stopped the engine (short of memory, updated): flutter_tts never reconnects alone.
      await tts.setEngine(await tts.getDefaultEngine);
      await tts.setLanguage(store.course.tts);
    }
    if (store.voice case final v?) await tts.setVoice(v);
    await tts.setSpeechRate(_rate(slow));
    if (turn == _turn && await tts.speak(text) != 1) throw Exception();
    return true;
  } catch (_) {
    messenger.currentState
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text('Voix ${store.course.voiceName} indisponible'),
          action: SnackBarAction(label: 'Réglages', onPressed: openTtsSettings),
        ),
      );
    return false;
  }
}

/// Speaks with the phone's voice, which tells when it ends, and returns then or once it's interrupted. False if
/// nothing could be heard.
Future<bool> speakToEnd(String text, {bool slow = false}) async {
  final end = Completer<bool>();
  var started = false;
  void done(bool ok) {
    // Before the start, it's the end of what was being said before.
    if (started && !end.isCompleted) end.complete(ok);
  }

  tts
    ..setStartHandler(() => started = true)
    ..setCompletionHandler(() => done(true))
    ..setCancelHandler(() => done(true))
    ..setErrorHandler((_) {
      started = true;
      done(false);
    });
  Future<bool> speaking() async => await speakWithPhone(text, slow: slow) && await end.future;
  return speaking().timeout(Duration(seconds: 6 + text.length), onTimeout: () => true); // an engine that never tells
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
        if (v is Map && store.course.speaks('${v['locale']}') && !'${v['name']}'.endsWith('-language'))
          {for (final e in v.entries) '${e.key}': '${e.value}'},
    ]..sort((a, b) => '${a['name']}'.compareTo('${b['name']}'));
  } catch (_) {
    return [];
  }
}

bool isOnline(Map<String, String> voice) => voice['network_required'] == '1';
bool isMissing(Map<String, String> voice) => '${voice['features']}'.contains('notInstalled');

/// The longest recording: the assistant hears 30 seconds at most, silences included ([wav] in local.dart).
const maxRecording = Duration(seconds: 28);

/// Records the microphone, asking for its permission the first time. Throws user-facing messages.
Future<void> startRecording() async {
  await stopSpeech(); // or it would be recorded
  try {
    await android.invokeMethod('record');
  } on PlatformException catch (e) {
    throw e.code == 'denied'
        ? 'Pour parler, autorisez le micro pour LLLearner dans les réglages du téléphone'
        : 'Micro indisponible : une autre app l’utilise peut-être';
  }
}

/// How loud each tenth of a second recorded since the last call was (0 to 32767).
Future<List<int>> recordedLevels() async => await android.invokeListMethod<int>('recordedLevels') ?? const [];

/// Whether the screen stays on, during a spoken conversation: nobody touches it.
Future<void> keepAwake(bool on) => android.invokeMethod('keepAwake', on).catchError((_) => null);

/// Ends the recording: 16-bit mono PCM at 16 kHz, kept in memory only.
Future<Uint8List> stopRecording() async => await android.invokeMethod<Uint8List>('stopRecording') ?? Uint8List(0);

const android = MethodChannel('lllearner/android');

/// Schedules or cancels the daily reminder (Reminder.kt). Called at each launch too, since
/// Android drops alarms when the app is updated or force-stopped. [ask]: request the
/// notification permission (Android 13+).
Future<void> syncReminder({bool ask = false}) => android
    .invokeMethod('setReminder', {'on': store.reminder, 'minutes': store.reminderAt, 'db': store.userDb, 'ask': ask})
    .catchError((_) => null);

/// Android's text-to-speech settings, where voices are installed.
Future<void> openTtsSettings() => android.invokeMethod('openTtsSettings').catchError((_) => null);
