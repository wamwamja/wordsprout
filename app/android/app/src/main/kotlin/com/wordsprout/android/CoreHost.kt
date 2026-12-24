package com.wordsprout.android

import android.content.Context
import android.content.res.AssetManager
import java.io.File

/**
 * Opens the single C++ core for the process and keeps it alive independently of
 * the Flutter engine. Dart attaches to the returned handle through dart:ffi, so
 * TV sharing keeps working while the UI is destroyed or the app is in the
 * background (v1.6, ADR-0007).
 */
object CoreHost {
    const val VERSION = "1.6.4"

    @Volatile
    private var handle: Long = 0L

    @Volatile
    var dataRoot: String = ""
        private set

    @Volatile
    var dictionaryPath: String = ""
        private set

    private val lock = Any()

    external fun nativeOpenCore(
        dataRoot: String,
        appVersion: String,
        dictionaryPath: String?
    ): Long

    external fun nativeCloseCore(handle: Long)

    external fun nativeVersion(): String

    /** Idempotent; safe from the refresh/UI thread and from TvHostService. */
    fun ensureOpen(context: Context): Long = synchronized(lock) {
        if (handle != 0L) return handle
        val files = context.filesDir
        val root = File(files, "WordSprout").apply { mkdirs() }
        val dictionary = File(files, "ecdict/ecdict.sqlite")
        dictionary.parentFile?.mkdirs()
        copyDictionary(context.assets, dictionary)
        dataRoot = root.absolutePath
        dictionaryPath = dictionary.absolutePath
        val opened = nativeOpenCore(dataRoot, VERSION, dictionaryPath)
        check(opened != 0L) { "无法打开词芽核心" }
        handle = opened
        return handle
    }

    fun attachInfo(context: Context): Map<String, Any> {
        ensureOpen(context)
        return mapOf(
            "address" to handle,
            "dataRoot" to dataRoot,
            "dictionaryPath" to dictionaryPath,
            "version" to VERSION
        )
    }

    private fun copyDictionary(assets: AssetManager, target: File) {
        // The packaged asset is authoritative; a size mismatch (for example
        // after an APK upgrade) replaces the old copy atomically. The dictionary
        // is stored uncompressed so openFd() reports its real length.
        val expected = try {
            assets.openFd("ecdict/ecdict.sqlite").use { it.length }
        } catch (_: Exception) {
            if (target.exists() && target.length() > 0) return
            null
        }
        if (expected != null && target.exists() && target.length() == expected) return
        val temporary = File(target.parentFile, "ecdict.sqlite.tmp")
        try {
            assets.open("ecdict/ecdict.sqlite").use { input ->
                temporary.outputStream().use { output -> input.copyTo(output, 256 * 1024) }
            }
            if (temporary.length() <= 0) {
                temporary.delete()
                return
            }
            if (!temporary.renameTo(target)) {
                target.delete()
                temporary.renameTo(target)
            }
        } catch (_: Exception) {
            temporary.delete()
        }
    }
}
