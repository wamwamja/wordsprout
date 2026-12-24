package com.wordsprout.android

import android.app.Application
import android.app.NotificationChannel
import android.app.NotificationManager

class WordSproutApplication : Application() {
    override fun onCreate() {
        super.onCreate()
        System.loadLibrary("wordsprout")
        TtsBridge.init(this)
        val manager = getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(
            NotificationChannel(
                TvHostService.CHANNEL_ID,
                getString(R.string.tv_host_channel),
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = getString(R.string.tv_host_channel_description)
                setShowBadge(false)
            }
        )
    }
}
