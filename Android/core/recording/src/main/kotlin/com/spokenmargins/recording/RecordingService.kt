package com.spokenmargins.recording

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import com.spokenmargins.core.recording.R

/** Keeps the microphone while the screen is off or another app is in front, and says so in the notification shade. */
class RecordingService : Service() {
    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val manager = getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(
            NotificationChannel(CHANNEL, getString(R.string.recording_channel), NotificationManager.IMPORTANCE_LOW))
        val open = packageManager.getLaunchIntentForPackage(packageName)
            ?.let { PendingIntent.getActivity(this, 0, it, PendingIntent.FLAG_IMMUTABLE) }
        val notification = Notification.Builder(this, CHANNEL)
            .setSmallIcon(android.R.drawable.ic_btn_speak_now)
            .setContentTitle(getString(R.string.recording_notification))
            .setContentIntent(open)
            .setOngoing(true)
            .build()
        // Refused when the app may not use the microphone from the background; the recording screen then says so.
        runCatching {
            if (Build.VERSION.SDK_INT >= 30) {
                startForeground(ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE)
            } else {
                startForeground(ID, notification)
            }
        }.onFailure { stopSelf() }
        foreground = true
        // The recording ended before Android got here; only now may the service stop.
        if (!wanted) stopSelf()
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        foreground = false
    }

    companion object {
        @Volatile private var wanted = false
        @Volatile private var foreground = false

        private const val CHANNEL = "margin-recording"
        private const val ID = 4201

        fun start(context: Context) {
            wanted = true
            runCatching { context.startForegroundService(Intent(context, RecordingService::class.java)) }
        }

        fun stop(context: Context) {
            wanted = false
            // Android kills an app whose service stops before it has shown its notification.
            if (foreground) context.stopService(Intent(context, RecordingService::class.java))
        }
    }
}
