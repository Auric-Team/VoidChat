package com.example.voidchat

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent

/**
 * Receives notification Accept / Decline actions and forwards them into
 * [VoidCallService] so ringtone, notification, and WebSocket cleanup stay in one place.
 */
class CallActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action ?: return
        val callJson = intent.getStringExtra(VoidCallService.EXTRA_CALL_JSON)
        val callId = intent.getStringExtra(VoidCallService.EXTRA_CALL_ID)

        val serviceIntent = Intent(context, VoidCallService::class.java).apply {
            this.action = action
            if (callJson != null) putExtra(VoidCallService.EXTRA_CALL_JSON, callJson)
            if (callId != null) putExtra(VoidCallService.EXTRA_CALL_ID, callId)
        }
        context.startService(serviceIntent)
    }
}
