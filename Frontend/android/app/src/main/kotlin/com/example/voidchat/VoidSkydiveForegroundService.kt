package com.example.voidchat

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat

/**
 * Keeps VoidChat's Skydive session alive while the agent operates external apps
 * (Chrome, Settings, YouTube, etc.), with a persistent STOP notification action
 * and a bounded 20-minute PARTIAL_WAKE_LOCK.
 *
 * Android 14+ guard: includes FOREGROUND_SERVICE_TYPE_MICROPHONE only when
 * voice capture is explicitly active AND RECORD_AUDIO is granted.
 */
class VoidSkydiveForegroundService : Service() {
    companion object {
        const val CHANNEL_ID = "voidchat_skydive_agent"
        const val NOTIFICATION_ID = 42071

        const val ACTION_START = "com.example.voidchat.skydive.START"
        const val ACTION_UPDATE = "com.example.voidchat.skydive.UPDATE"
        const val ACTION_STOP = "com.example.voidchat.skydive.STOP"
        const val ACTION_EMERGENCY_STOP = "com.example.voidchat.skydive.EMERGENCY_STOP"

        const val EXTRA_STATUS = "status"
        const val EXTRA_TASK = "task"
        const val EXTRA_VOICE_ACTIVE = "voice_active"

        private const val MAX_WAKELOCK_MS = 20L * 60L * 1000L
    }

    private var wakeLock: PowerManager.WakeLock? = null

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onCreate() {
        super.onCreate()
        ensureChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        when (intent?.action) {
            ACTION_EMERGENCY_STOP -> {
                VoidSkydiveAccessibilityService.instance?.triggerEmergencyStop("notification")
                releaseWakeLock()
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf()
                return START_NOT_STICKY
            }

            ACTION_STOP -> {
                releaseWakeLock()
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf()
                return START_NOT_STICKY
            }

            ACTION_START, ACTION_UPDATE, null -> {
                val status = intent?.getStringExtra(EXTRA_STATUS)?.takeIf { it.isNotBlank() }
                    ?: "Active"
                val task = intent?.getStringExtra(EXTRA_TASK).orEmpty()
                val voiceActive = intent?.getBooleanExtra(EXTRA_VOICE_ACTIVE, false) ?: false

                acquireBoundedWakeLock()
                val notification = buildNotification(status, task)
                startForegroundSafe(notification, voiceActive)
                return START_NOT_STICKY
            }
        }
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        releaseWakeLock()
        super.onDestroy()
    }

    private fun startForegroundSafe(notification: Notification, voiceActive: Boolean) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val hasMicPermission = ContextCompat.checkSelfPermission(
                this,
                Manifest.permission.RECORD_AUDIO,
            ) == PackageManager.PERMISSION_GRANTED

            var fgsType = ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
            if (voiceActive && hasMicPermission && Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                fgsType = fgsType or ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE
            }
            try {
                startForeground(NOTIFICATION_ID, notification, fgsType)
            } catch (_: SecurityException) {
                startForeground(
                    NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
                )
            }
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
    }

    private fun buildNotification(status: String, task: String): Notification {
        val openAppIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
        }
        val openPending = PendingIntent.getActivity(
            this,
            1,
            openAppIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val stopIntent = Intent(this, VoidSkydiveForegroundService::class.java).apply {
            action = ACTION_EMERGENCY_STOP
        }
        val stopPending = PendingIntent.getService(
            this,
            2,
            stopIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val body = if (task.isNotBlank()) "$status · $task" else "$status · Tap STOP to halt"
        return NotificationCompat.Builder(this, CHANNEL_ID)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle("Void Skydive Agent")
            .setContentText(body)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setCategory(NotificationCompat.CATEGORY_SERVICE)
            .setContentIntent(openPending)
            .addAction(0, "STOP", stopPending)
            .build()
    }

    private fun ensureChannel() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val mgr = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val channel = NotificationChannel(
            CHANNEL_ID,
            "Void Skydive Agent",
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = "Keeps VoidChat Skydive active across apps with an instant STOP control"
            setShowBadge(false)
        }
        mgr.createNotificationChannel(channel)
    }

    private fun acquireBoundedWakeLock() {
        try {
            val existing = wakeLock
            if (existing != null && existing.isHeld) return
            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
            wakeLock = pm.newWakeLock(
                PowerManager.PARTIAL_WAKE_LOCK,
                "VoidChat:SkydiveAgent",
            ).apply {
                setReferenceCounted(false)
                acquire(MAX_WAKELOCK_MS)
            }
        } catch (_: Exception) {
        }
    }

    private fun releaseWakeLock() {
        try {
            val wl = wakeLock
            if (wl != null && wl.isHeld) {
                wl.release()
            }
        } catch (_: Exception) {
        }
        wakeLock = null
    }
}
