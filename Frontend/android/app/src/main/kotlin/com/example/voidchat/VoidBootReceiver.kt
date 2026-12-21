package com.example.voidchat

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import androidx.core.content.ContextCompat

/**
 * Restarts [VoidCallService] after device reboot when a signed-in session exists.
 */
class VoidBootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != Intent.ACTION_BOOT_COMPLETED) return
        if (!VoidCallPrefs.hasCredentials(context)) return

        val serviceIntent = Intent(context, VoidCallService::class.java).apply {
            action = VoidCallService.ACTION_SYNC
        }
        try {
            ContextCompat.startForegroundService(context, serviceIntent)
        } catch (_: Exception) {
            // Android 14+ OEM restrictions may defer foreground start until next app open.
        }
    }
}
