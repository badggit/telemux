package com.badggit.telemux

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
import io.flutter.plugin.common.EventChannel

object TerminalForegroundServiceEvents {
    private var eventSink: EventChannel.EventSink? = null

    fun attach(sink: EventChannel.EventSink) {
        eventSink = sink
    }

    fun detachCurrent() {
        eventSink = null
    }

    fun notifyTaskRemoved() {
        eventSink?.success("taskRemoved")
    }
}

class TerminalForegroundService : Service() {
    // startForegroundService() imposes an fgRequired obligation that only startForeground() can
    // discharge: stopping first would kill the process with
    // ForegroundServiceDidNotStartInTimeException. So the notification is always posted, and only
    // then may the service withdraw when it turns out it cannot display it.
    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        showForegroundNotification()
        if (!canDisplayForegroundNotification(this)) {
            stopForeground(STOP_FOREGROUND_REMOVE)
            stopSelf(startId)
        }
        return START_NOT_STICKY
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        TerminalForegroundServiceEvents.notifyTaskRemoved()
        stopForeground(STOP_FOREGROUND_REMOVE)
        stopSelf()
    }

    override fun onDestroy() {
        stopForeground(STOP_FOREGROUND_REMOVE)
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    // Ensures the channel itself instead of relying on canDisplayForegroundNotification() having run
    // first: the notification must never be posted to a channel that does not exist yet.
    private fun showForegroundNotification() {
        getSystemService(NotificationManager::class.java)?.let { ensureNotificationChannel(it) }
        val notification = Notification.Builder(this, notificationChannelId)
            .setContentTitle("TeleMux")
            .setContentText("Terminal session active")
            .setContentIntent(createLaunchIntent())
            .setSmallIcon(R.mipmap.ic_launcher)
            .setOngoing(true)
            .build()

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
            startForeground(
                notificationId,
                notification,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE,
            )
        } else {
            startForeground(notificationId, notification)
        }
    }

    private fun createLaunchIntent(): PendingIntent {
        val intent = Intent(this, MainActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        }
        return PendingIntent.getActivity(
            this,
            0,
            intent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
    }

    companion object {
        const val notificationChannelId = "telemux.active_terminal.v1"
        private const val notificationId = 1401

        // Creating the channel here is deliberate, not a leftover: MainActivity gates the service
        // start on this predicate, so on a first launch a pure check would read a channel that does
        // not exist yet, report "unavailable", and deadlock the service into never starting.
        fun canDisplayForegroundNotification(context: Context): Boolean {
            val notificationManager = context.getSystemService(NotificationManager::class.java)
                ?: return false
            val channel = ensureNotificationChannel(notificationManager)
            return notificationManager.areNotificationsEnabled() &&
                channel != null &&
                channel.importance != NotificationManager.IMPORTANCE_NONE
        }

        private fun ensureNotificationChannel(
            notificationManager: NotificationManager,
        ): NotificationChannel? {
            notificationManager.createNotificationChannel(
                NotificationChannel(
                    notificationChannelId,
                    "Active terminal",
                    NotificationManager.IMPORTANCE_LOW,
                ),
            )
            return notificationManager.getNotificationChannel(notificationChannelId)
        }
    }
}
