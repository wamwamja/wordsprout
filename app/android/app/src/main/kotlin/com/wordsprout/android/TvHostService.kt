package com.wordsprout.android

import android.app.Notification
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.net.wifi.WifiManager
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import androidx.core.app.NotificationCompat

/**
 * Keeps the process (and therefore the C++ LAN server) alive while TV sharing is
 * enabled. The service itself runs no Flutter engine; it only holds the
 * Wi-Fi/multicast/wake locks and shows the persistent notification.
 */
class TvHostService : Service() {
    private var wifiLock: WifiManager.WifiLock? = null
    private var multicastLock: WifiManager.MulticastLock? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private val main = Handler(Looper.getMainLooper())
    private val renewWakeLock = object : Runnable {
        override fun run() {
            if (!running) return
            if (wakeLock?.isHeld != true) {
                wakeLock?.acquire(10 * 60 * 1000L)
            }
            main.postDelayed(this, 9 * 60 * 1000L)
        }
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        running = true
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        return try {
            CoreHost.ensureOpen(this)
            startForeground(NOTIFICATION_ID, buildNotification())
            acquireLocks()
            main.removeCallbacks(renewWakeLock)
            main.postDelayed(renewWakeLock, 9 * 60 * 1000L)
            START_STICKY
        } catch (_: Exception) {
            stopSelf()
            START_NOT_STICKY
        }
    }

    override fun onDestroy() {
        main.removeCallbacks(renewWakeLock)
        releaseLocks()
        running = false
        super.onDestroy()
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        // Swiping the task away must not stop TV review; the notification stays.
        super.onTaskRemoved(rootIntent)
    }

    private fun acquireLocks() {
        val wifi = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
        if (wifiLock == null) {
            wifiLock = wifi?.createWifiLock(WifiManager.WIFI_MODE_FULL_HIGH_PERF, "wordsprout:tvs")
        }
        if (multicastLock == null) {
            multicastLock = wifi?.createMulticastLock("wordsprout:tvs")?.apply {
                setReferenceCounted(false)
            }
        }
        if (wifiLock?.isHeld != true) wifiLock?.acquire()
        if (multicastLock?.isHeld != true) multicastLock?.acquire()
        val power = applicationContext.getSystemService(Context.POWER_SERVICE) as? PowerManager
        if (wakeLock == null) {
            wakeLock = power?.newWakeLock(
                PowerManager.PARTIAL_WAKE_LOCK,
                "wordsprout:tvs"
            )?.apply { setReferenceCounted(false) }
        }
        if (wakeLock?.isHeld != true) {
            // Ten-minute chunks; the service renews while TV sharing stays on.
            wakeLock?.acquire(10 * 60 * 1000L)
        }
    }

    private fun releaseLocks() {
        if (wakeLock?.isHeld == true) wakeLock?.release()
        if (multicastLock?.isHeld == true) multicastLock?.release()
        if (wifiLock?.isHeld == true) wifiLock?.release()
        wakeLock = null
        multicastLock = null
        wifiLock = null
    }

    private fun buildNotification(): Notification {
        val open = PendingIntent.getActivity(
            this,
            0,
            Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.drawable.ic_stat_tv)
            .setContentTitle(getString(R.string.tv_host_title))
            .setContentText(getString(R.string.tv_host_text))
            .setOngoing(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setContentIntent(open)
            .build()
    }

    companion object {
        const val CHANNEL_ID = "tv_host"
        const val NOTIFICATION_ID = 4101

        @Volatile
        var running = false
            private set

        fun start(context: Context) {
            val intent = Intent(context, TvHostService::class.java)
            context.startForegroundService(intent)
        }

        fun stop(context: Context) {
            context.stopService(Intent(context, TvHostService::class.java))
        }
    }
}
