package com.betterrun.runepreview

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.util.Log
import dev.rune.BetterRunActivity

/** Location and BLE are owned by the process capture worker while this service is foreground. */
class RecordingService : Service() {
    private val recorder by lazy { RecordingController.get(this) }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent == null) {
            stopSelf(startId)
            return START_NOT_STICKY
        }
        try {
            val notification = notification()
            if (Build.VERSION.SDK_INT >= 29) {
                val bluetooth = if (intent.getBooleanExtra("belt", false)) ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE else 0
                startForeground(NOTIFICATION, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION or bluetooth)
            } else startForeground(NOTIFICATION, notification)
            recorder.serviceStarted(this)
        } catch (error: RuntimeException) {
            Log.e("BetterRun", "Android didn't start the recording service", error)
            recorder.serviceFailed()
            stopSelf(startId)
        }
        return START_NOT_STICKY
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onDestroy() {
        recorder.serviceStopped(this)
        super.onDestroy()
    }

    private fun notification(): Notification {
        val manager = getSystemService(NotificationManager::class.java)
        manager.createNotificationChannel(NotificationChannel(CHANNEL, "Run recording", NotificationManager.IMPORTANCE_LOW))
        val launch = Intent(this, BetterRunActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP)
        val open = PendingIntent.getActivity(this, 0, launch, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
        return Notification.Builder(this, CHANNEL)
            .setContentTitle("Better Run recording")
            .setContentText("Open Better Run to pause, finish or review your run.")
            .setSmallIcon(android.R.drawable.ic_menu_mylocation)
            .setContentIntent(open)
            .setOngoing(true)
            .build()
    }

    companion object {
        private const val CHANNEL = "run-recording"
        private const val NOTIFICATION = 1
    }
}
