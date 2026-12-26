package com.eylexander.lllearner

import android.Manifest
import android.annotation.SuppressLint
import android.app.ActivityManager
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaDataSource
import android.media.MediaPlayer
import android.media.MediaRecorder
import android.media.PlaybackParams
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.speech.tts.TextToSpeech
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import kotlin.concurrent.thread
import kotlin.math.sqrt

// Bridge to the Claude app (see lib/coach.dart): opens Claude directly with a
// prefilled message, and receives text shared back from Claude. Also opens the
// text-to-speech settings, where the course language's voice is installed, sets the daily
// reminder (Reminder.kt), picks the backup file to restore, plays the voice packs' clips, and records
// what the learner says.
class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null
    private var pendingShare: String? = null
    private var picking: MethodChannel.Result? = null // waits for the file picker
    private var player: MediaPlayer? = null
    private var starting: MethodChannel.Result? = null // waits for the player to start
    private var recorder: Recorder? = null
    private var asking: MethodChannel.Result? = null // waits for the microphone's permission

    override fun onCreate(savedInstanceState: Bundle?) {
        pendingShare = sharedText(intent)
        super.onCreate(savedInstanceState)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        sharedText(intent)?.let { channel?.invokeMethod("sharedText", it) }
    }

    override fun onDestroy() {
        endClip(true)
        recorder?.stop()
        super.onDestroy()
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode != MICROPHONE) return
        val result = asking ?: return
        asking = null
        if (grantResults.firstOrNull() == PackageManager.PERMISSION_GRANTED) record(result)
        else result.error("denied", null, null)
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != PICK_FILE) return
        val result = picking ?: return
        picking = null
        val uri = data?.data ?: return result.success(null)
        thread { // the file may come from the network (Drive)
            val bytes = try { read(uri) } catch (e: Exception) { null }
            runOnUiThread { if (bytes == null) result.error("unreadable", null, null) else result.success(bytes) }
        }
    }

    override fun configureFlutterEngine(engine: FlutterEngine) {
        super.configureFlutterEngine(engine)
        channel = MethodChannel(engine.dartExecutor.binaryMessenger, "lllearner/claude").apply {
            setMethodCallHandler { call, result ->
                when (call.method) {
                    "openClaude" -> result.success(openClaude(call.arguments as String))
                    "takeSharedText" -> result.success(pendingShare).also { pendingShare = null }
                    else -> result.notImplemented()
                }
            }
        }
        MethodChannel(engine.dartExecutor.binaryMessenger, "lllearner/android").setMethodCallHandler { call, result ->
            when (call.method) {
                "openTtsSettings" -> result.success(openTtsSettings())
                // For the API key (lib/store.dart) and the packs (lib/packs.dart).
                "noBackupDir" -> result.success(noBackupFilesDir.path)
                "freeBytes" -> result.success(noBackupFilesDir.usableSpace)
                // Whether the phone can run the local assistant (lib/packs.dart, lib/local.dart).
                "device" -> {
                    val memory = ActivityManager.MemoryInfo()
                    getSystemService(ActivityManager::class.java).getMemoryInfo(memory)
                    result.success(
                        mapOf(
                            "api" to Build.VERSION.SDK_INT, "abi" to Build.SUPPORTED_ABIS[0],
                            "ram" to memory.totalMem, "free" to memory.availMem,
                        )
                    )
                }
                "pickFile" -> pickFile(result)
                "playClip" -> playClip(call.argument("ogg")!!, call.argument<Double>("speed")!!.toFloat(), result)
                "stopClip" -> {
                    endClip(true)
                    result.success(null)
                }
                "record" -> record(result)
                "recordedLevels" -> result.success(recorder?.levels())
                "keepAwake" -> {
                    if (call.arguments as Boolean) window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    else window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    result.success(null)
                }
                "stopRecording" -> {
                    result.success(recorder?.stop())
                    recorder = null
                }
                "setReminder" -> {
                    val on = call.argument<Boolean>("on")!!
                    Reminder.set(this, on, call.argument<Int>("minutes")!!, call.argument<String>("db")!!)
                    if (on && call.argument<Boolean>("ask") == true && Build.VERSION.SDK_INT >= 33 &&
                        checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
                    ) requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 1)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    /** Android's TTS settings (no public constant), else the engine's voice-data installer. */
    private fun openTtsSettings(): Boolean {
        for (action in listOf("com.android.settings.TTS_SETTINGS", TextToSpeech.Engine.ACTION_INSTALL_TTS_DATA)) {
            try {
                startActivity(Intent(action).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                return true
            } catch (e: ActivityNotFoundException) {
                continue
            }
        }
        return false
    }

    /** Any file: apps that store a .json disagree on its type, and lib/store.dart checks the content. */
    private fun pickFile(result: MethodChannel.Result) {
        picking?.success(null)
        picking = result
        try {
            @Suppress("DEPRECATION")
            startActivityForResult(
                Intent(Intent.ACTION_OPEN_DOCUMENT).addCategory(Intent.CATEGORY_OPENABLE).setType("*/*"), PICK_FILE,
            )
        } catch (e: ActivityNotFoundException) {
            picking = null
            result.error("unreadable", null, null)
        }
    }

    /** The whole file, or null over [MAX_BACKUP] bytes: far more than every word of every course takes. */
    private fun read(uri: Uri): ByteArray? = contentResolver.openInputStream(uri)?.use {
        val out = java.io.ByteArrayOutputStream()
        val buffer = ByteArray(64 * 1024)
        while (true) {
            val n = it.read(buffer)
            if (n < 0) return out.toByteArray()
            out.write(buffer, 0, n)
            if (out.size() > MAX_BACKUP) return null
        }
        null
    }

    /** Answers true once the clip plays (or was stopped before), false if it can't be played. */
    private fun playClip(ogg: ByteArray, speed: Float, result: MethodChannel.Result) {
        endClip(true)
        starting = result
        try {
            player = MediaPlayer()
            player!!.apply {
                setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                        .build()
                )
                setOnErrorListener { _, _, _ -> endClip(false); true }
                // Later: slowed down, the end is still being heard, and release() would cut it.
                setOnCompletionListener { done ->
                    Handler(Looper.getMainLooper()).postDelayed({ if (player === done) endClip(true) }, 2000)
                }
                setOnPreparedListener {
                    try {
                        it.playbackParams = PlaybackParams().setPitch(1f).setSpeed(speed)
                        it.start()
                        starting?.success(true)
                        starting = null
                    } catch (e: RuntimeException) { // a speed the phone can't do
                        endClip(false)
                    }
                }
                setDataSource(Clip(ogg))
                prepareAsync()
            }
        } catch (e: Exception) {
            endClip(false)
        }
    }

    private fun endClip(ok: Boolean) {
        starting?.success(ok)
        starting = null
        player?.release()
        player = null
    }

    /** Answers once the microphone records, after asking for its permission if needed. */
    private fun record(result: MethodChannel.Result) {
        if (checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
            asking?.error("denied", null, null)
            asking = result
            return requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), MICROPHONE)
        }
        recorder?.stop()
        recorder = try { Recorder() } catch (e: RuntimeException) { null } // another app holds the microphone
        if (recorder == null) result.error("unavailable", null, null) else result.success(null)
    }

    /** Records at once, in memory only: 16-bit mono PCM at 16 kHz, what the assistant hears (lib/local.dart). */
    @SuppressLint("MissingPermission")
    private class Recorder {
        private val mic = AudioRecord(
            MediaRecorder.AudioSource.VOICE_RECOGNITION, RATE, AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT, 2 * RATE, // a second
        )
        private val sound = java.io.ByteArrayOutputStream()
        private var levels = mutableListOf<Int>()
        @Volatile private var on = true
        private val reading: Thread

        init {
            try {
                mic.startRecording()
                check(mic.recordingState == AudioRecord.RECORDSTATE_RECORDING)
            } catch (e: IllegalStateException) {
                mic.release()
                throw e
            }
            reading = thread {
                val buffer = ByteArray(RATE / 5) // a tenth of a second
                while (on && sound.size() < MAX_SECONDS * 2 * RATE) {
                    val n = mic.read(buffer, 0, buffer.size)
                    if (n <= 0) break
                    sound.write(buffer, 0, n)
                    synchronized(this) { levels.add(level(buffer, n)) }
                }
                mic.release()
            }
        }

        /** The volume (RMS) of a piece. */
        private fun level(pcm: ByteArray, size: Int): Int {
            var sum = 0.0
            for (i in 0 until size - 1 step 2) {
                val s = ((pcm[i + 1].toInt() shl 8) or (pcm[i].toInt() and 0xff)).toDouble()
                sum += s * s
            }
            return sqrt(sum / (size / 2)).toInt()
        }

        /** The volume of each tenth of a second since the last call. */
        fun levels(): List<Int> = synchronized(this) { levels.also { levels = mutableListOf() } }

        fun stop(): ByteArray {
            on = false
            reading.join()
            return sound.toByteArray()
        }
    }

    private class Clip(private val data: ByteArray) : MediaDataSource() {
        override fun readAt(position: Long, buffer: ByteArray, offset: Int, size: Int): Int {
            if (position >= data.size) return -1
            val n = minOf(size, data.size - position.toInt())
            data.copyInto(buffer, offset, position.toInt(), position.toInt() + n)
            return n
        }

        override fun getSize() = data.size.toLong()
        override fun close() {}
    }

    private companion object {
        const val PICK_FILE = 2
        const val MICROPHONE = 3
        const val RATE = 16000
        const val MAX_SECONDS = 30 // lib/audio.dart stops before
        const val MAX_BACKUP = 32 * 1024 * 1024
    }

    // Not when reopened from recents: Android replays the share that started the task.
    private fun sharedText(i: Intent?) =
        if (i?.action == Intent.ACTION_SEND && (i.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) == 0)
            i.getStringExtra(Intent.EXTRA_TEXT) else null

    private fun openClaude(text: String) = try {
        startActivity(
            Intent(Intent.ACTION_SEND)
                .setType("text/plain")
                .putExtra(Intent.EXTRA_TEXT, text)
                .setPackage("com.anthropic.claude")
                // Split screen next to the lessons (Android 12L+); a plain launch where unsupported.
                .addFlags(Intent.FLAG_ACTIVITY_LAUNCH_ADJACENT or Intent.FLAG_ACTIVITY_NEW_TASK)
        )
        true
    } catch (e: ActivityNotFoundException) {
        false
    }
}
