package com.wordsprout.android

import android.content.Context
import android.media.AudioAttributes
import android.media.MediaPlayer
import android.util.Log
import com.k2fsa.sherpa.onnx.OfflineTts
import com.k2fsa.sherpa.onnx.OfflineTtsConfig
import com.k2fsa.sherpa.onnx.OfflineTtsModelConfig
import com.k2fsa.sherpa.onnx.OfflineTtsVitsModelConfig
import java.io.File
import java.security.MessageDigest

/**
 * Bundled offline English speech (v1.6.1).
 *
 * A public-domain Piper/LJSpeech VITS voice runs on sherpa-onnx (Apache-2.0),
 * loaded straight from the APK assets. It replaces Android's system TTS, which
 * is unavailable or Chinese-only on many phones (including Xiaomi's engine).
 * The core still receives a WAV path through the same JNI method signatures.
 */
object TtsBridge {
    private const val TAG = "WordSproutTts"
    private const val ASSET_DIR = "tts"
    private const val MODEL = "$ASSET_DIR/en_US-libritts_r-medium.onnx"
    private const val TOKENS = "$ASSET_DIR/tokens.txt"
    private const val DATA_DIR = "$ASSET_DIR/espeak-ng-data"
    // LibriTTS-R sid 4: a female voice close to Lessac; 0.85x slows isolated
    // words down so the final consonants are not swallowed.
    private const val SPEAKER_ID = 4
    private const val SPEED = 0.85f
    // Changing the voice/model must invalidate previously cached UI audio.
    private const val CACHE_DIR = "tts-ui-libritts-r-sid4-v2"

    private val lock = Any()
    private val synthesisLock = Any()
    private var appContext: Context? = null
    private var engine: OfflineTts? = null
    private var modelPresent = false
    private var loadFailed = false
    private var player: MediaPlayer? = null

    external fun nativeInitTts()

    fun init(context: Context) {
        synchronized(lock) {
            if (appContext != null) return
            appContext = context.applicationContext
            modelPresent = hasModel(context)
        }
        nativeInitTts()
        // Older builds cached LJSpeech audio under cache/tts-ui; never reuse it.
        runCatching { File(context.cacheDir, "tts-ui").deleteRecursively() }
        Log.d(TAG, "init modelPresent=$modelPresent")
        if (modelPresent) {
            // Load ONNX once in the background so the first word is not delayed
            // by model initialization.
            Thread {
                Log.d(TAG, "preload thread start")
                runCatching { ensureEngine() }
                    .onFailure { Log.e(TAG, "TTS preload failed", it) }
            }.start()
        } else {
            Log.w(TAG, "TTS assets missing; pronunciation is unavailable")
        }
    }

    private fun hasModel(context: Context): Boolean {
        return try {
            context.assets.open(MODEL).close()
            context.assets.open("$DATA_DIR/phontab").close()
            true
        } catch (_: Exception) {
            false
        }
    }

    /// espeak-ng reads its data through normal file I/O, not AssetManager, so
    /// the bundled tables must be copied to the private files directory once.
    private fun dataDir(context: Context): String {
        val target = File(context.filesDir, "tts/espeak-ng-data")
        Log.d(TAG, "dataDir $target exists=${target.exists()}")
        if (!File(target, "en_dict").exists()) {
            copyAssetDir(context, DATA_DIR, target)
            Log.d(TAG, "dataDir copied")
        }
        return target.absolutePath
    }

    private fun copyAssetDir(context: Context, assetPath: String, target: File) {
        val children = context.assets.list(assetPath).orEmpty()
        if (children.isEmpty()) {
            target.parentFile?.mkdirs()
            context.assets.open(assetPath).use { input ->
                target.outputStream().use { output -> input.copyTo(output) }
            }
            return
        }
        target.mkdirs()
        for (child in children) {
            copyAssetDir(context, "$assetPath/$child", File(target, child))
        }
    }

    private fun ensureEngine(): OfflineTts? = synchronized(lock) {
        Log.d(TAG, "ensureEngine enter engine=${engine != null} failed=$loadFailed")
        engine?.let { return it }
        if (loadFailed) return null
        val context = appContext ?: return null
        if (!modelPresent) return null
        try {
            val config = OfflineTtsConfig(
                model = OfflineTtsModelConfig(
                    vits = OfflineTtsVitsModelConfig(
                        model = MODEL,
                        tokens = TOKENS,
                        dataDir = dataDir(context),
                    ),
                    numThreads = 2,
                    debug = false,
                    provider = "cpu",
                ),
            )
            val start = System.currentTimeMillis()
            val created = OfflineTts(context.assets, config)
            engine = created
            Log.i(
                TAG,
                "engine ready in ${System.currentTimeMillis() - start} ms " +
                    "rate=${created.sampleRate()} speakers=${created.numSpeakers()}"
            )
            created
        } catch (error: Throwable) {
            loadFailed = true
            Log.e(TAG, "cannot load bundled TTS", error)
            null
        }
    }

    @JvmStatic
    fun isAvailable(): Boolean = modelPresent || engine != null

    @JvmStatic
    fun synthesize(text: String, path: String): Boolean {
        val trimmed = text.trim()
        if (trimmed.isEmpty()) return false
        val spoken = if (trimmed.last() in ".!?") trimmed else "$trimmed."
        val tts = ensureEngine() ?: return false
        return synchronized(synthesisLock) {
            try {
                val start = System.currentTimeMillis()
                val audio = tts.generate(spoken, SPEAKER_ID, SPEED)
                if (audio.samples.isEmpty()) {
                    Log.w(TAG, "empty audio for '$spoken'")
                    return@synchronized false
                }
                val saved = audio.save(path)
                Log.i(
                    TAG,
                    "synth '$spoken' sid=$SPEAKER_ID ${audio.samples.size} samples @" +
                        "${audio.sampleRate} Hz in ${System.currentTimeMillis() - start} ms " +
                        "saved=$saved"
                )
                saved
            } catch (error: Throwable) {
                Log.e(TAG, "synthesis failed for '$spoken'", error)
                false
            }
        }
    }

    /** UI playback for a card without a recording. */
    fun speak(text: String) {
        val context = appContext ?: return
        Thread {
            try {
                val dir = File(context.cacheDir, CACHE_DIR).apply { mkdirs() }
                val file = File(dir, sha1(text) + ".wav")
                if (!file.exists() || file.length() == 0L) {
                    if (!synthesize(text, file.absolutePath)) return@Thread
                }
                play(file)
            } catch (error: Throwable) {
                Log.e(TAG, "speak failed", error)
            }
        }.start()
    }

    private fun play(file: File) {
        stop()
        val next = MediaPlayer()
        next.setAudioAttributes(
            AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_ASSISTANCE_ACCESSIBILITY)
                .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                .build()
        )
        next.setDataSource(file.absolutePath)
        next.setOnPreparedListener { it.start() }
        next.setOnCompletionListener { stop() }
        next.setOnErrorListener { _, _, _ ->
            stop()
            true
        }
        synchronized(lock) { player = next }
        next.prepareAsync()
    }

    fun stop() {
        val current = synchronized(lock) {
            val value = player
            player = null
            value
        } ?: return
        try {
            if (current.isPlaying) current.stop()
        } catch (_: Exception) {
        }
        current.release()
    }

    fun shutdown() {
        stop()
        synchronized(lock) {
            engine?.release()
            engine = null
            appContext = null
        }
    }

    private fun sha1(text: String): String {
        val digest = MessageDigest.getInstance("SHA-1").digest(text.toByteArray())
        return digest.joinToString("") { "%02x".format(it) }
    }
}
