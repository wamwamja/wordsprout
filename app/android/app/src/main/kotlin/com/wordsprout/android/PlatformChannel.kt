package com.wordsprout.android

import android.Manifest
import android.app.Activity
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Matrix
import android.media.ExifInterface
import android.media.MediaPlayer
import android.media.MediaRecorder
import android.net.Uri
import android.net.nsd.NsdManager
import android.net.nsd.NsdServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.system.Os
import android.system.OsConstants
import android.webkit.MimeTypeMap
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.net.Inet4Address
import java.net.NetworkInterface
import java.util.UUID

/**
 * Kotlin implementation of the existing `wordsprout/platform` channel. Method
 * names match macOS so the shared Flutter UI keeps one code path.
 */
class PlatformChannel(
    private val activity: MainActivity,
    messenger: BinaryMessenger
) : MethodChannel.MethodCallHandler {

    private val channel = MethodChannel(messenger, CHANNEL)
    private val main = Handler(Looper.getMainLooper())

    private var pendingResult: MethodChannel.Result? = null
    private var pendingAction: ((Int, Intent?) -> Unit)? = null
    private var permissionResult: MethodChannel.Result? = null
    private var permissionAction: ((Boolean) -> Unit)? = null

    private var exportUri: Uri? = null
    private var recorder: MediaRecorder? = null
    private var recordingFile: File? = null
    private var lastRecordingFile: File? = null
    private var recordingTimer: Runnable? = null
    private var player: MediaPlayer? = null
    private var libraryDiscoveryRunning = false

    init {
        channel.setMethodCallHandler(this)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "acquireCore" -> result.success(CoreHost.attachInfo(activity))
                "paths" -> result.success(
                    mapOf(
                        "dataRoot" to CoreHost.dataRoot,
                        "cacheDir" to activity.cacheDir.absolutePath,
                        "filesDir" to activity.filesDir.absolutePath,
                        "dictionaryPath" to CoreHost.dictionaryPath
                    )
                )
                "capabilities" -> result.success(capabilities())
                "deviceName" -> result.success(deviceName())
                "discoverSyncHosts" -> discoverSyncHosts(result)
                "version" -> result.success(CoreHost.nativeVersion())
                "keychainRead" -> readSecret(call, result)
                "keychainSave" -> saveSecret(call, result)
                "keychainDelete" -> deleteSecret(call, result)
                "pickImage" -> pickImage(result)
                "takePhoto" -> takePhoto(result)
                "readClipboardImage" -> result.success(readClipboardImage())
                "pickAudio" -> pickDocument(
                    arrayOf("audio/*"), "audio", result
                )
                "pickBackupFile" -> pickDocument(
                    arrayOf("application/zip", "application/octet-stream"),
                    "backup", result
                )
                "pickSyncInvitation" -> pickDocument(
                    arrayOf("application/json", "application/octet-stream", "text/plain"),
                    "sync-invite", result
                )
                "pickSnapshotFile" -> pickDocument(
                    arrayOf("application/octet-stream", "application/x-sqlite3", "*/*"),
                    "snapshot", result
                )
                "chooseExportPath" -> chooseExportPath(call, result)
                "commitExport" -> commitExport(call, result)
                "openPath" -> openPath(call, result)
                "startRecording" -> startRecording(result)
                "stopRecording" -> stopRecording(result)
                "playAudio" -> playAudio(call, result)
                "stopAudio" -> {
                    stopPlayback()
                    TtsBridge.stop()
                    result.success(null)
                }
                "speak" -> {
                    TtsBridge.speak(call.argument<String>("text").orEmpty())
                    result.success(null)
                }
                "notificationPermission" -> notificationPermission(result)
                "startTvHost" -> {
                    TvHostService.start(activity)
                    result.success(true)
                }
                "stopTvHost" -> {
                    TvHostService.stop(activity)
                    result.success(true)
                }
                "tvHostMode" -> result.success("background")
                "tvHostRunning" -> result.success(TvHostService.running)
                "wifiInfo" -> result.success(wifiInfo())
                "setKeepScreenOn" -> {
                    val on = call.argument<Boolean>("on") ?: false
                    if (on) {
                        activity.window.addFlags(
                            android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
                        )
                    } else {
                        activity.window.clearFlags(
                            android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
                        )
                    }
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        } catch (error: Exception) {
            result.error("platform_error", error.message ?: "平台操作失败", null)
        }
    }

    private fun capabilities(): Map<String, Any> = mapOf(
        "platform" to "android",
        "pickImage" to true,
        "takePhoto" to true,
        "clipboardImage" to true,
        "audioLibrary" to true,
        "backupFiles" to true,
        "saveExport" to true,
        "recording" to true,
        "systemTts" to TtsBridge.isAvailable(),
        "secretStore" to true,
        "tvHost" to "background",
        "openDataFolder" to false
    )

    private fun deviceName(): String {
        val model = Build.MODEL?.trim().orEmpty()
        return if (model.isEmpty()) "Android" else model
    }

    @Suppress("DEPRECATION")
    private fun discoverSyncHosts(result: MethodChannel.Result) {
        if (libraryDiscoveryRunning) {
            result.error("discovery_busy", "正在搜索词库同步服务器", null)
            return
        }
        val manager = activity.getSystemService(Context.NSD_SERVICE) as NsdManager
        val multicast = runCatching {
            activity.applicationContext.getSystemService(WifiManager::class.java)
                ?.createMulticastLock("WordSproutSyncDiscovery")?.apply {
                    setReferenceCounted(false)
                    acquire()
                }
        }.getOrNull()
        val pending = ArrayDeque<NsdServiceInfo>()
        val found = linkedMapOf<String, Map<String, String>>()
        var finished = false
        var resolving = false
        libraryDiscoveryRunning = true

        fun resolveNext() {
            if (finished || resolving || pending.isEmpty()) return
            resolving = true
            val item = pending.removeFirst()
            manager.resolveService(item, object : NsdManager.ResolveListener {
                override fun onResolveFailed(service: NsdServiceInfo, code: Int) {
                    main.post { resolving = false; resolveNext() }
                }
                override fun onServiceResolved(service: NsdServiceInfo) {
                    main.post {
                        if (finished) return@post
                        val resolvedAddress = if (Build.VERSION.SDK_INT >= 34) {
                            service.hostAddresses.firstOrNull { it is Inet4Address }
                        } else service.host as? Inet4Address
                        val advertisedAddress = service.attributes["ipv4"]?.toString(Charsets.UTF_8)
                            ?.let { Os.inet_pton(OsConstants.AF_INET, it) }
                        val address = advertisedAddress ?: resolvedAddress
                        if (address != null && !address.isAnyLocalAddress &&
                            (address.address[0].toInt() and 0xff) < 224 && service.port in 1..65535) {
                            val endpoint = "${address.hostAddress}:${service.port}"
                            found[endpoint] = mapOf(
                                "name" to service.serviceName,
                                "address" to endpoint,
                                "server_id" to (service.attributes["server_id"]?.toString(Charsets.UTF_8) ?: "")
                            )
                        }
                        resolving = false
                        resolveNext()
                    }
                }
            })
        }

        val listener = object : NsdManager.DiscoveryListener {
            fun finish() {
                if (finished) return
                finished = true
                runCatching { manager.stopServiceDiscovery(this) }
                multicast?.release()
                if (found.isNotEmpty()) {
                    libraryDiscoveryRunning = false
                    result.success(found.values.toList())
                    return
                }
                val context = activity.applicationContext
                Thread({
                    val hosts = runCatching { LibraryBroadcastDiscovery.discover(context) }.getOrDefault(emptyList())
                    main.post {
                        libraryDiscoveryRunning = false
                        result.success(hosts)
                    }
                }, "WordSproutLibraryDiscovery").start()
            }
            override fun onDiscoveryStarted(type: String) {}
            override fun onDiscoveryStopped(type: String) {}
            override fun onServiceLost(service: NsdServiceInfo) {}
            override fun onStopDiscoveryFailed(type: String, code: Int) {}
            override fun onStartDiscoveryFailed(type: String, code: Int) { main.post { finish() } }
            override fun onServiceFound(service: NsdServiceInfo) {
                main.post {
                    if (!finished) {
                        pending.addLast(service)
                        resolveNext()
                    }
                }
            }
        }
        try {
            manager.discoverServices("_wordsprout-sync._tcp", NsdManager.PROTOCOL_DNS_SD, listener)
            main.postDelayed({ listener.finish() }, 4200)
        } catch (error: RuntimeException) {
            libraryDiscoveryRunning = false
            multicast?.release()
            throw error
        }
    }

    // ---- secrets -----------------------------------------------------------

    private fun account(call: MethodCall): String =
        call.argument<String>("account")?.takeIf { it.isNotEmpty() }
            ?: throw IllegalArgumentException("缺少密钥名称")

    private fun readSecret(call: MethodCall, result: MethodChannel.Result) {
        result.success(SecretStore.read(activity, account(call)))
    }

    private fun saveSecret(call: MethodCall, result: MethodChannel.Result) {
        val value = call.argument<String>("value")
            ?: throw IllegalArgumentException("密钥内容无效")
        result.success(SecretStore.save(activity, account(call), value))
    }

    private fun deleteSecret(call: MethodCall, result: MethodChannel.Result) {
        result.success(SecretStore.delete(activity, account(call)))
    }

    // ---- media pickers -----------------------------------------------------

    private fun pickImage(result: MethodChannel.Result) {
        val picker = if (Build.VERSION.SDK_INT >= 33) {
            Intent(MediaStore.ACTION_PICK_IMAGES).setType("image/*")
        } else {
            null
        }
        val intent = if (picker != null && picker.resolveActivity(activity.packageManager) != null) {
            picker
        } else {
            Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "image/*"
            }
        }
        launch(intent, result) { _, data ->
            val uri = data?.data
            if (uri == null) {
                result.success(null)
            } else {
                copyToCache(uri, "images", result)
            }
        }
    }

    private fun takePhoto(result: MethodChannel.Result) {
        val intent = Intent(MediaStore.ACTION_IMAGE_CAPTURE)
        if (intent.resolveActivity(activity.packageManager) == null) {
            result.error("camera_unavailable", "这台设备没有可用的相机应用", null)
            return
        }
        val directory = File(activity.cacheDir, "photos").apply { mkdirs() }
        val file = File(directory, "photo-" + UUID.randomUUID() + ".jpg")
        val uri = FileProvider.getUriForFile(
            activity, activity.packageName + ".fileprovider", file
        )
        intent.putExtra(MediaStore.EXTRA_OUTPUT, uri)
        intent.clipData = android.content.ClipData.newRawUri("photo", uri)
        intent.addFlags(Intent.FLAG_GRANT_WRITE_URI_PERMISSION)
        launch(intent, result) { _, _ ->
            if (!file.exists() || file.length() == 0L) {
                result.success(null)
                return@launch
            }
            Thread {
                try {
                    normalizePhoto(file)
                    main.post { result.success(file.absolutePath) }
                } catch (error: Exception) {
                    main.post {
                        result.error("camera_failed", error.message ?: "无法读取照片", null)
                    }
                }
            }.start()
        }
    }

    private fun readClipboardImage(): String? {
        val manager = activity.getSystemService(Context.CLIPBOARD_SERVICE) as? ClipboardManager
            ?: return null
        val clip = manager.primaryClip ?: return null
        if (clip.itemCount == 0) return null
        val item = clip.getItemAt(0)
        val uri = item.uri ?: return null
        val type = activity.contentResolver.getType(uri).orEmpty()
        if (!type.startsWith("image/")) return null
        val extension = MimeTypeMap.getSingleton().getExtensionFromMimeType(type) ?: "png"
        val target = File(
            File(activity.cacheDir, "clipboard").apply { mkdirs() },
            "paste-" + UUID.randomUUID() + "." + extension
        )
        return try {
            activity.contentResolver.openInputStream(uri)?.use { input ->
                target.outputStream().use { output -> input.copyTo(output) }
            }
            target.absolutePath
        } catch (_: Exception) {
            target.delete()
            null
        }
    }

    private fun pickDocument(
        mimeTypes: Array<String>,
        folder: String,
        result: MethodChannel.Result
    ) {
        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "*/*"
            putExtra(Intent.EXTRA_MIME_TYPES, mimeTypes)
        }
        launch(intent, result) { _, data ->
            val uri = data?.data
            if (uri == null) {
                result.success(null)
            } else {
                copyToCache(uri, folder, result)
            }
        }
    }

    /** Copies a SAF URI to the cache on a worker thread; UI stays responsive. */
    private fun copyToCache(uri: Uri, folder: String, result: MethodChannel.Result) {
        val directory = File(activity.cacheDir, folder).apply { mkdirs() }
        val display = displayName(uri)
        val extension = display.substringAfterLast('.', "").lowercase()
            .filter { it.isLetterOrDigit() }
        val suffix = if (extension.isEmpty()) "" else "." + extension
        val target = File(directory, folder + "-" + UUID.randomUUID() + suffix)
        Thread {
            try {
                activity.contentResolver.openInputStream(uri)?.use { input ->
                    target.outputStream().use { output -> input.copyTo(output, 256 * 1024) }
                } ?: throw IllegalStateException("无法读取所选文件")
                if (target.length() == 0L) throw IllegalStateException("所选文件为空")
                main.post { result.success(target.absolutePath) }
            } catch (error: Exception) {
                target.delete()
                main.post {
                    result.error("copy_failed", error.message ?: "复制文件失败", null)
                }
            }
        }.start()
    }

    private fun displayName(uri: Uri): String {
        return try {
            activity.contentResolver.query(uri, null, null, null, null)?.use { cursor ->
                val index = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (index >= 0 && cursor.moveToFirst()) cursor.getString(index) else ""
            } ?: ""
        } catch (_: Exception) {
            ""
        }
    }

    private fun normalizePhoto(file: File) {
        val degrees = try {
            val exif = ExifInterface(file.absolutePath)
            when (exif.getAttributeInt(
                ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL
            )) {
                ExifInterface.ORIENTATION_ROTATE_90 -> 90f
                ExifInterface.ORIENTATION_ROTATE_180 -> 180f
                ExifInterface.ORIENTATION_ROTATE_270 -> 270f
                else -> 0f
            }
        } catch (_: Exception) {
            0f
        }
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(file.absolutePath, bounds)
        var sample = 1
        while (bounds.outWidth / sample > 4096 || bounds.outHeight / sample > 4096) {
            sample *= 2
        }
        val options = BitmapFactory.Options().apply { inSampleSize = sample }
        val bitmap = BitmapFactory.decodeFile(file.absolutePath, options) ?: return
        if (degrees == 0f && sample == 1) {
            bitmap.recycle()
            return
        }
        val matrix = Matrix().apply { postRotate(degrees) }
        val rotated = Bitmap.createBitmap(bitmap, 0, 0, bitmap.width, bitmap.height, matrix, true)
        if (rotated !== bitmap) bitmap.recycle()
        file.outputStream().use { output ->
            rotated.compress(Bitmap.CompressFormat.JPEG, 90, output)
        }
        rotated.recycle()
    }

    // ---- export through SAF -------------------------------------------------

    private fun chooseExportPath(call: MethodCall, result: MethodChannel.Result) {
        val suggested = call.argument<String>("suggestedName") ?: "词芽备份.zip"
        val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
            addCategory(Intent.CATEGORY_OPENABLE)
            type = "application/zip"
            putExtra(Intent.EXTRA_TITLE, suggested)
        }
        val directory = File(activity.cacheDir, "exports").apply { mkdirs() }
        val staging = File(directory, "export-" + UUID.randomUUID() + ".zip")
        launch(intent, result) { _, data ->
            val uri = data?.data
            if (uri == null) {
                result.success(null)
            } else {
                exportUri = uri
                result.success(staging.absolutePath)
            }
        }
    }

    private fun commitExport(call: MethodCall, result: MethodChannel.Result) {
        val path = call.argument<String>("path")
        val uri = exportUri
        if (path == null || uri == null) {
            result.error("no_export", "没有待保存的备份文件", null)
            return
        }
        val source = File(path)
        Thread {
            try {
                activity.contentResolver.openOutputStream(uri, "wt")?.use { output ->
                    source.inputStream().use { input -> input.copyTo(output, 256 * 1024) }
                } ?: throw IllegalStateException("无法写入所选位置")
                source.delete()
                exportUri = null
                main.post { result.success(true) }
            } catch (error: Exception) {
                main.post {
                    result.error("export_failed", error.message ?: "保存备份失败", null)
                }
            }
        }.start()
    }

    private fun openPath(call: MethodCall, result: MethodChannel.Result) {
        val path = call.argument<String>("path")
        val file = path?.let { File(it) }
        if (file == null || !file.exists() || file.isDirectory) {
            result.error("not_openable", "这个位置不能在手机上打开", null)
            return
        }
        val uri = FileProvider.getUriForFile(
            activity, activity.packageName + ".fileprovider", file
        )
        val mime = activity.contentResolver.getType(uri)
            ?: MimeTypeMap.getSingleton()
                .getMimeTypeFromExtension(file.extension.lowercase())
            ?: "*/*"
        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, mime)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        activity.startActivity(Intent.createChooser(intent, "打开"))
        result.success(null)
    }

    // ---- audio -------------------------------------------------------------

    private fun startRecording(result: MethodChannel.Result) {
        if (activity.checkSelfPermission(Manifest.permission.RECORD_AUDIO) ==
            PackageManager.PERMISSION_GRANTED
        ) {
            startRecordingNow(result)
            return
        }
        requestPermission(Manifest.permission.RECORD_AUDIO, result) { granted ->
            if (granted) startRecordingNow(result) else result.success(false)
        }
    }

    private fun startRecordingNow(result: MethodChannel.Result) {
        try {
            stopRecordingInternal()
            val directory = File(activity.cacheDir, "recordings").apply { mkdirs() }
            val file = File(directory, "rec-" + UUID.randomUUID() + ".m4a")
            @Suppress("DEPRECATION")
            val mediaRecorder = if (Build.VERSION.SDK_INT >= 31) {
                MediaRecorder(activity)
            } else {
                MediaRecorder()
            }
            mediaRecorder.apply {
                setAudioSource(MediaRecorder.AudioSource.MIC)
                setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
                setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
                setAudioEncodingBitRate(96_000)
                setAudioSamplingRate(44_100)
                setOutputFile(file.absolutePath)
                prepare()
                start()
            }
            recorder = mediaRecorder
            recordingFile = file
            lastRecordingFile = file
            val stop = Runnable {
                val current = recorder
                if (current != null) {
                    stopRecordingInternal()
                }
            }
            recordingTimer = stop
            main.postDelayed(stop, 10_000L)
            result.success(true)
        } catch (error: Exception) {
            stopRecordingInternal()
            result.success(false)
        }
    }

    private fun stopRecording(result: MethodChannel.Result) {
        val file = stopRecordingInternal() ?: lastRecordingFile
        if (file != null && file.exists() && file.length() > 0) {
            lastRecordingFile = file
            result.success(file.absolutePath)
        } else {
            result.success(null)
        }
    }

    private fun stopRecordingInternal(): File? {
        recordingTimer?.let { main.removeCallbacks(it) }
        recordingTimer = null
        val file = recordingFile
        val mediaRecorder = recorder
        recorder = null
        recordingFile = null
        if (mediaRecorder != null) {
            try {
                mediaRecorder.stop()
            } catch (_: RuntimeException) {
                // Too short: the file is unusable and is cleaned up below.
                file?.delete()
            }
            try {
                mediaRecorder.release()
            } catch (_: Exception) {
                // ignore
            }
        }
        return file
    }

    private fun playAudio(call: MethodCall, result: MethodChannel.Result) {
        val path = call.argument<String>("path")
        if (path == null) {
            result.error("invalid_path", "缺少音频路径", null)
            return
        }
        stopPlayback()
        try {
            player = MediaPlayer().apply {
                setDataSource(path)
                setOnPreparedListener { start() }
                setOnErrorListener { _, _, _ ->
                    stopPlayback()
                    true
                }
                prepareAsync()
            }
            result.success(null)
        } catch (error: Exception) {
            stopPlayback()
            result.error("play_failed", error.message ?: "无法播放音频", null)
        }
    }

    private fun stopPlayback() {
        player?.let {
            try {
                if (it.isPlaying) it.stop()
            } catch (_: Exception) {
                // ignore
            }
            it.release()
        }
        player = null
    }

    // ---- permissions and activity results ----------------------------------

    private fun notificationPermission(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < 33) {
            result.success(true)
            return
        }
        if (activity.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED
        ) {
            result.success(true)
            return
        }
        requestPermission(Manifest.permission.POST_NOTIFICATIONS, result) { granted ->
            result.success(granted)
        }
    }

    private fun requestPermission(
        permission: String,
        result: MethodChannel.Result,
        onResult: (Boolean) -> Unit
    ) {
        if (permissionResult != null) {
            result.error("busy", "正在等待另一个系统授权", null)
            return
        }
        permissionResult = result
        permissionAction = onResult
        activity.requestPermissions(arrayOf(permission), REQUEST_PERMISSION)
    }

    private fun launch(
        intent: Intent,
        result: MethodChannel.Result,
        onResult: (Int, Intent?) -> Unit
    ) {
        if (pendingResult != null) {
            result.error("busy", "请先完成当前的选择", null)
            return
        }
        pendingResult = result
        pendingAction = onResult
        activity.startActivityForResult(intent, REQUEST_PICK)
    }

    fun handleActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_PICK) return false
        val result = pendingResult ?: return true
        val action = pendingAction
        pendingResult = null
        pendingAction = null
        if (action == null) {
            result.success(null)
            return true
        }
        if (resultCode != Activity.RESULT_OK) {
            // User cancelled: callers treat null/empty as "keep what was there".
            if (resultCode == Activity.RESULT_CANCELED) {
                result.success(null)
            } else {
                result.error("picker_failed", "选择没有完成", null)
            }
            return true
        }
        try {
            action(resultCode, data)
        } catch (error: Exception) {
            result.error("picker_failed", error.message ?: "选择失败", null)
        }
        return true
    }

    fun handlePermissionResult(requestCode: Int, grantResults: IntArray): Boolean {
        if (requestCode != REQUEST_PERMISSION) return false
        val result = permissionResult ?: return true
        val action = permissionAction
        permissionResult = null
        permissionAction = null
        val granted = grantResults.isNotEmpty() &&
            grantResults[0] == PackageManager.PERMISSION_GRANTED
        if (action != null) {
            action(granted)
        } else {
            result.success(granted)
        }
        return true
    }

    private fun wifiInfo(): Map<String, Any?> {
        val manager = activity.applicationContext
            .getSystemService(Context.WIFI_SERVICE) as? android.net.wifi.WifiManager
        @Suppress("DEPRECATION")
        val ssid = manager?.connectionInfo?.ssid?.trim('"')
        var ip: String? = null
        try {
            for (network in NetworkInterface.getNetworkInterfaces()) {
                if (!network.isUp || network.isLoopback) continue
                if (network.name.startsWith("tun") || network.name.startsWith("rmnet")) continue
                for (address in network.inetAddresses) {
                    if (!address.isLoopbackAddress && address.hostAddress?.contains(':') == false) {
                        ip = address.hostAddress
                        break
                    }
                }
                if (ip != null) break
            }
        } catch (_: Exception) {
            // Best effort only.
        }
        return mapOf("ssid" to ssid, "ip" to ip, "name" to deviceName())
    }

    companion object {
        private const val CHANNEL = "wordsprout/platform"
        private const val REQUEST_PICK = 4101
        private const val REQUEST_PERMISSION = 4102
    }
}
