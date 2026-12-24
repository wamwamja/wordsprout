package com.wordsprout.wordsprout_tv

import android.content.Context
import android.media.MediaPlayer
import android.net.wifi.WifiManager
import android.os.Bundle
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var player: MediaPlayer? = null
    private var multicastLock: WifiManager.MulticastLock? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.wordsprout.tv/platform",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "getDocumentsDir" -> result.success(filesDir.absolutePath)
                "acquireMulticastLock" -> {
                    try {
                        acquireMulticastLock()
                        result.success(null)
                    } catch (error: Exception) {
                        result.error("multicast_failed", error.message, null)
                    }
                }
                "releaseMulticastLock" -> {
                    releaseMulticastLock()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.wordsprout.tv/audio",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "play" -> {
                    val path = call.argument<String>("path")
                    if (path.isNullOrEmpty()) {
                        result.error("bad_path", "缺少音频路径", null)
                    } else {
                        try {
                            playAudio(path)
                            result.success(null)
                        } catch (error: Exception) {
                            result.error("play_failed", error.message, null)
                        }
                    }
                }
                "stop" -> {
                    stopAudio()
                    result.success(null)
                }
                "setKeepScreenOn" -> {
                    val enabled = call.argument<Boolean>("enabled") ?: true
                    if (enabled) {
                        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    } else {
                        window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                    }
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    /// 电视靠 UDP 广播发现主机；持 MulticastLock 可提高锁屏/省电时的接收率。
    private fun acquireMulticastLock() {
        if (multicastLock?.isHeld == true) return
        val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager ?: return
        multicastLock = wifi.createMulticastLock("wordsprout-tv-multicast").apply {
            setReferenceCounted(false)
            acquire()
        }
    }

    private fun releaseMulticastLock() {
        val current = multicastLock ?: return
        multicastLock = null
        try {
            if (current.isHeld) current.release()
        } catch (_: Exception) {
            // 忽略释放失败。
        }
    }

    private fun playAudio(path: String) {
        stopAudio()
        val next = MediaPlayer()
        player = next
        next.setDataSource(path)
        next.setOnPreparedListener { media ->
            if (player === media) {
                media.start()
            }
        }
        next.setOnCompletionListener { media ->
            if (player === media) {
                player = null
            }
            media.release()
        }
        next.setOnErrorListener { media, _, _ ->
            if (player === media) {
                player = null
            }
            media.release()
            true
        }
        next.prepareAsync()
    }

    private fun stopAudio() {
        val current = player
        player = null
        if (current != null) {
            try {
                if (current.isPlaying) current.stop()
            } catch (_: Exception) {
                // 已释放或未准备好；直接释放即可。
            }
            try {
                current.release()
            } catch (_: Exception) {
                // 忽略。
            }
        }
    }

    override fun onDestroy() {
        stopAudio()
        releaseMulticastLock()
        super.onDestroy()
    }
}
