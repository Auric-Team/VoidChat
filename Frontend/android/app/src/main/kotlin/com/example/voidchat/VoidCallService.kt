package com.example.voidchat

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.media.Ringtone
import android.media.RingtoneManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.VibrationEffect
import android.os.Vibrator
import android.os.VibratorManager
import androidx.core.app.NotificationCompat
import androidx.core.app.Person
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import org.json.JSONObject
import java.net.URLEncoder
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import kotlin.math.min

/**
 * Self-hosted closed-app incoming call & ongoing call persistence service.
 *
 * - Connects with `&mode=background` so a closed app NEVER marks the user active.
 * - Uses direct `PendingIntent.getActivity` -> `MainActivity` on Accept so
 *   Android 14–16 Background Activity Launch (BAL) restrictions never block it.
 * - Elevates to `MICROPHONE | PHONE_CALL` foreground mode with `PARTIAL_WAKE_LOCK`
 *   during active calls so minimizing the app never drops voice/video.
 * - Plays telecom-grade pulsing ringback via `ToneGenerator` on outgoing calls.
 */
class VoidCallService : Service() {
    companion object {
        const val ACTION_SYNC = "com.example.voidchat.action.SYNC"
        const val ACTION_STOP = "com.example.voidchat.action.STOP"
        const val ACTION_ACCEPT = "com.example.voidchat.action.ACCEPT"
        const val ACTION_DECLINE = "com.example.voidchat.action.DECLINE"
        const val ACTION_DISMISS = "com.example.voidchat.action.DISMISS"
        const val ACTION_STOP_RINGING = "com.example.voidchat.action.STOP_RINGING"
        const val ACTION_ENTER_ACTIVE_CALL = "com.example.voidchat.action.ENTER_ACTIVE_CALL"
        const val ACTION_EXIT_ACTIVE_CALL = "com.example.voidchat.action.EXIT_ACTIVE_CALL"
        const val ACTION_END_ACTIVE_CALL = "com.example.voidchat.action.END_ACTIVE_CALL"
        const val ACTION_START_RINGBACK = "com.example.voidchat.action.START_RINGBACK"
        const val ACTION_STOP_RINGBACK = "com.example.voidchat.action.STOP_RINGBACK"

        const val ACTION_DISMISS_INCOMING_UI = "com.example.voidchat.action.DISMISS_INCOMING_UI"
        const val ACTION_END_ACTIVE_CALL_UI = "com.example.voidchat.action.END_ACTIVE_CALL_UI"

        const val EXTRA_CALL_JSON = "extra_call_json"
        const val EXTRA_CALL_ID = "extra_call_id"
        const val EXTRA_CALL_ACTION = "extra_call_action"
        const val EXTRA_PEER_NAME = "extra_peer_name"
        const val EXTRA_MEDIA_TYPE = "extra_media_type"

        private const val CHANNEL_BACKGROUND = "voidchat_bg_conn"
        private const val CHANNEL_CALLS = "voidchat_incoming_calls"
        private const val CHANNEL_ACTIVE_CALL = "voidchat_active_call"
        private const val CHANNEL_MISSED_CALLS = "voidchat_missed_calls"
        private const val NOTIF_ID_BG = 4100
        private const val NOTIF_ID_CALL = 4101
        private const val NOTIF_ID_ACTIVE_CALL = 4102
        private const val NOTIF_ID_MISSED_BASE = 4200
        private const val HEARTBEAT_INTERVAL_MS = 25_000L
        private const val MAX_RECONNECT_MS = 30_000L
        private const val RINGBACK_SAMPLE_RATE = 16_000
        private const val RINGBACK_TONE_MS = 2_000
        private const val RINGBACK_SILENCE_MS = 3_500
        private const val ACTIVE_CALL_WAKELOCK_MS = 4 * 60 * 60 * 1000L
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val worker = Executors.newSingleThreadExecutor()
    private val httpClient = OkHttpClient.Builder()
        .connectTimeout(15, TimeUnit.SECONDS)
        .readTimeout(0, TimeUnit.MILLISECONDS)
        .pingInterval(25, TimeUnit.SECONDS)
        .build()

    @Volatile
    private var activeSocket: WebSocket? = null

    @Volatile
    private var connecting = false

    @Volatile
    private var stopped = false

    private var reconnectAttempts = 0
    private var activeIncomingCallId: String? = null
    private var activeIncomingCallJson: String? = null
    private var activeIncomingIsGroup = false
    private var inActiveCall = false
    private var ringtone: Ringtone? = null
    private var vibrator: Vibrator? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private var ringbackTrack: AudioTrack? = null

    private val reconnectRunnable = Runnable { connectIfNeeded() }
    private val heartbeatRunnable = object : Runnable {
        override fun run() {
            val ws = activeSocket
            if (ws != null && !VoidCallPrefs.isUiForeground(this@VoidCallService)) {
                val frame = JSONObject()
                    .put("type", "ping")
                    .put("ts", System.currentTimeMillis())
                ws.send(frame.toString())
                mainHandler.postDelayed(this, HEARTBEAT_INTERVAL_MS)
            }
        }
    }

    override fun onCreate() {
        super.onCreate()
        ensureChannels()
        startQuietForeground()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        stopped = false
        when (intent?.action) {
            ACTION_STOP -> {
                stopped = true
                inActiveCall = false
                stopRingback()
                releaseWakeLock()
                closeSocket()
                stopRingingAndCancelCallNotification()
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf()
                return START_NOT_STICKY
            }

            ACTION_STOP_RINGING -> {
                stopRingback()
                stopRingingAndCancelCallNotification()
                return START_STICKY
            }

            ACTION_ACCEPT -> {
                val json = intent.getStringExtra(EXTRA_CALL_JSON) ?: activeIncomingCallJson
                val callId = intent.getStringExtra(EXTRA_CALL_ID) ?: activeIncomingCallId
                handleAcceptAction(callId, json)
                return START_STICKY
            }

            ACTION_DECLINE -> {
                val callId = intent.getStringExtra(EXTRA_CALL_ID) ?: activeIncomingCallId
                handleDeclineAction(callId)
                return START_STICKY
            }

            ACTION_DISMISS -> {
                val callId = intent.getStringExtra(EXTRA_CALL_ID)
                if (callId.isNullOrBlank() || callId == activeIncomingCallId) {
                    stopRingingAndCancelCallNotification()
                }
                return START_STICKY
            }

            ACTION_ENTER_ACTIVE_CALL -> {
                val peerName = intent.getStringExtra(EXTRA_PEER_NAME) ?: "VoidChat call"
                val mediaType = intent.getStringExtra(EXTRA_MEDIA_TYPE) ?: "audio"
                enterActiveCallMode(peerName, mediaType)
                return START_STICKY
            }

            ACTION_EXIT_ACTIVE_CALL -> {
                exitActiveCallMode()
                return START_STICKY
            }

            ACTION_END_ACTIVE_CALL -> {
                exitActiveCallMode()
                val endBroadcast = Intent(ACTION_END_ACTIVE_CALL_UI).apply {
                    setPackage(packageName)
                }
                sendBroadcast(endBroadcast)
                return START_STICKY
            }

            ACTION_START_RINGBACK -> {
                startRingback()
                return START_STICKY
            }

            ACTION_STOP_RINGBACK -> {
                stopRingback()
                return START_STICKY
            }

            else -> {
                syncConnectionState()
                return START_STICKY
            }
        }
    }

    override fun onDestroy() {
        stopped = true
        mainHandler.removeCallbacks(reconnectRunnable)
        mainHandler.removeCallbacks(heartbeatRunnable)
        stopRingback()
        releaseWakeLock()
        closeSocket()
        stopRingingAndCancelCallNotification()
        worker.shutdownNow()
        super.onDestroy()
    }

    private fun syncConnectionState() {
        if (!VoidCallPrefs.hasCredentials(this)) {
            if (!inActiveCall) {
                closeSocket()
                stopRingingAndCancelCallNotification()
                stopForeground(STOP_FOREGROUND_REMOVE)
                stopSelf()
            }
            return
        }

        if (VoidCallPrefs.isUiForeground(this)) {
            mainHandler.removeCallbacks(reconnectRunnable)
            mainHandler.removeCallbacks(heartbeatRunnable)
            closeSocket()
            return
        }

        connectIfNeeded()
    }

    private fun connectIfNeeded() {
        if (stopped || VoidCallPrefs.isUiForeground(this)) return
        if (!VoidCallPrefs.hasCredentials(this)) return
        if (activeSocket != null || connecting) return

        connecting = true
        worker.execute {
            try {
                val baseUrl = VoidCallPrefs.getBaseUrl(this) ?: run {
                    connecting = false
                    return@execute
                }
                var token = VoidCallPrefs.getAccessToken(this)
                if (token.isNullOrBlank()) {
                    token = refreshTokensSync(baseUrl)
                }
                if (token.isNullOrBlank() || stopped || VoidCallPrefs.isUiForeground(this)) {
                    connecting = false
                    return@execute
                }

                val wsUrl = toWsUrl(baseUrl, token)
                val request = Request.Builder().url(wsUrl).build()
                activeSocket = httpClient.newWebSocket(request, object : WebSocketListener() {
                    override fun onOpen(webSocket: WebSocket, response: Response) {
                        connecting = false
                        reconnectAttempts = 0
                        mainHandler.removeCallbacks(heartbeatRunnable)
                        mainHandler.postDelayed(heartbeatRunnable, HEARTBEAT_INTERVAL_MS)
                    }

                    override fun onMessage(webSocket: WebSocket, text: String) {
                        handleIncomingFrame(text)
                    }

                    override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                        connecting = false
                        if (activeSocket === webSocket) activeSocket = null
                        mainHandler.removeCallbacks(heartbeatRunnable)

                        if (response?.code == 401) {
                            worker.execute {
                                val refreshed = refreshTokensSync(baseUrl)
                                if (refreshed != null) {
                                    reconnectAttempts = 0
                                    mainHandler.post { connectIfNeeded() }
                                }
                            }
                            return
                        }
                        scheduleReconnect()
                    }

                    override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
                        connecting = false
                        if (activeSocket === webSocket) activeSocket = null
                        mainHandler.removeCallbacks(heartbeatRunnable)
                        scheduleReconnect()
                    }
                })
            } catch (_: Exception) {
                connecting = false
                scheduleReconnect()
            }
        }
    }

    private fun refreshTokensSync(baseUrl: String): String? {
        val refreshToken = VoidCallPrefs.getRefreshToken(this) ?: return null
        return try {
            val payload = JSONObject().put("refreshToken", refreshToken).toString()
            val req = Request.Builder()
                .url("$baseUrl/api/auth/refresh")
                .post(payload.toRequestBody("application/json; charset=utf-8".toMediaType()))
                .build()
            httpClient.newCall(req).execute().use { res ->
                if (!res.isSuccessful) {
                    if (res.code == 401 || res.code == 403) {
                        VoidCallPrefs.clearAuth(this)
                    }
                    return null
                }
                val body = res.body?.string() ?: return null
                val json = JSONObject(body)
                val newAccess = json.optString("accessToken", "")
                val newRefresh = json.optString("refreshToken", "")
                if (newAccess.isBlank() || newRefresh.isBlank()) return null
                VoidCallPrefs.updateTokens(this, newAccess, newRefresh)
                newAccess
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun scheduleReconnect() {
        if (stopped || VoidCallPrefs.isUiForeground(this)) return
        if (!VoidCallPrefs.hasCredentials(this)) return
        mainHandler.removeCallbacks(reconnectRunnable)
        val exp = min(reconnectAttempts, 6)
        val delay = min(1000L * (1L shl exp), MAX_RECONNECT_MS)
        reconnectAttempts++
        mainHandler.postDelayed(reconnectRunnable, delay)
    }

    private fun closeSocket() {
        connecting = false
        val ws = activeSocket
        activeSocket = null
        try {
            ws?.close(1000, "ui_transition")
        } catch (_: Exception) {
            // Already closed.
        }
    }

    private fun handleIncomingFrame(raw: String) {
        val json = try {
            JSONObject(raw)
        } catch (_: Exception) {
            return
        }
        when (json.optString("type")) {
            "call.incoming" -> {
                val callId = json.optString("callId", "")
                if (callId.isBlank()) return
                mainHandler.post {
                    presentIncomingCall(callId, json, isGroup = false)
                }
            }

            "group_call.ring" -> {
                val callId = json.optString("callId", "")
                if (callId.isBlank()) return
                mainHandler.post {
                    presentIncomingCall(callId, json, isGroup = true)
                }
            }

            "call.ended", "call.declined", "call.accepted", "group_call.ended" -> {
                val frameType = json.optString("type")
                val callId = json.optString("callId", "")
                val reason = json.optString("reason", "")
                mainHandler.post {
                    if (callId.isNotBlank() && callId == activeIncomingCallId) {
                        val savedJson = activeIncomingCallJson
                        val wasGroup = activeIncomingIsGroup
                        stopRingingAndCancelCallNotification()

                        val isMissedReason = frameType == "call.ended" &&
                            !wasGroup &&
                            !inActiveCall &&
                            reason != "answered_elsewhere" &&
                            reason in setOf(
                                "timeout",
                                "cancelled",
                                "disconnected",
                                "caller_ended",
                                "ended",
                                "hangup",
                            )
                        if (isMissedReason && !savedJson.isNullOrBlank()) {
                            postMissedCallNotification(callId, savedJson)
                        }
                    }
                }
            }
        }
    }

    private fun presentIncomingCall(callId: String, json: JSONObject, isGroup: Boolean) {
        if (VoidCallPrefs.isUiForeground(this) || inActiveCall) return
        activeIncomingCallId = callId
        activeIncomingCallJson = json.toString()
        activeIncomingIsGroup = isGroup

        val callerObj = if (isGroup) {
            json.optJSONObject("startedBy")
        } else {
            json.optJSONObject("caller")
        }
        val displayName = if (isGroup) {
            json.optString("groupTitle").takeIf { it.isNotBlank() }
                ?: callerObj?.optString("displayName")?.takeIf { it.isNotBlank() }
                ?: "Group call"
        } else {
            callerObj?.optString("displayName")?.takeIf { it.isNotBlank() }
                ?: callerObj?.optString("username")?.takeIf { it.isNotBlank() }
                ?: "Incoming call"
        }
        val isVideo = json.optString("mediaType", "audio") == "video"

        val fullScreenIntent = Intent(this, IncomingCallActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
            putExtra(EXTRA_CALL_JSON, activeIncomingCallJson)
            putExtra(EXTRA_CALL_ID, callId)
        }
        val fullScreenPending = PendingIntent.getActivity(
            this,
            100,
            fullScreenIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        // Direct Activity PendingIntent bypasses Android 14–16 BAL restrictions
        // that block startActivity() from BroadcastReceivers when tapping Accept.
        val acceptActivityIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                Intent.FLAG_ACTIVITY_SINGLE_TOP or
                Intent.FLAG_ACTIVITY_CLEAR_TOP
            putExtra(EXTRA_CALL_ACTION, "accept")
            putExtra(EXTRA_CALL_JSON, activeIncomingCallJson)
            putExtra(EXTRA_CALL_ID, callId)
        }
        val acceptPending = PendingIntent.getActivity(
            this,
            101,
            acceptActivityIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val declineIntent = Intent(this, CallActionReceiver::class.java).apply {
            action = ACTION_DECLINE
            putExtra(EXTRA_CALL_ID, callId)
        }
        val declinePending = PendingIntent.getBroadcast(
            this,
            102,
            declineIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val callerPerson = Person.Builder()
            .setName(displayName)
            .setImportant(true)
            .build()

        val subtitle = when {
            isGroup && isVideo -> "Incoming group video call"
            isGroup -> "Incoming group voice call"
            isVideo -> "Incoming video call"
            else -> "Incoming voice call"
        }

        val callNotification = NotificationCompat.Builder(this, CHANNEL_CALLS)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(displayName)
            .setContentText(subtitle)
            .setCategory(NotificationCompat.CATEGORY_CALL)
            .setPriority(NotificationCompat.PRIORITY_MAX)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setOngoing(true)
            .setAutoCancel(false)
            .setFullScreenIntent(fullScreenPending, true)
            .setContentIntent(acceptPending)
            .setStyle(
                NotificationCompat.CallStyle.forIncomingCall(
                    callerPerson,
                    declinePending,
                    acceptPending,
                ).setIsVideo(isVideo),
            )
            .build()

        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        nm.notify(NOTIF_ID_CALL, callNotification)

        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    NOTIF_ID_CALL,
                    callNotification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC or
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_PHONE_CALL,
                )
            }
        } catch (_: Exception) {
            // Keep quiet dataSync foreground if OEM blocks phoneCall elevation.
        }

        startRinging()

        try {
            startActivity(fullScreenIntent)
        } catch (_: Exception) {
            // Full-screen intent notification covers locked/restricted launch cases.
        }
    }

    private fun enterActiveCallMode(peerName: String, mediaType: String) {
        inActiveCall = true
        stopRingback()
        stopRingingOnly()
        acquireWakeLock()

        val openIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
        }
        val contentPending = PendingIntent.getActivity(
            this,
            110,
            openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val endIntent = Intent(this, CallActionReceiver::class.java).apply {
            action = ACTION_END_ACTIVE_CALL
        }
        val endPending = PendingIntent.getBroadcast(
            this,
            111,
            endIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val label = if (mediaType == "video") "Active video call" else "Active voice call"
        val activeNotification = NotificationCompat.Builder(this, CHANNEL_ACTIVE_CALL)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle("VoidChat · $peerName")
            .setContentText(label)
            .setCategory(NotificationCompat.CATEGORY_CALL)
            .setPriority(NotificationCompat.PRIORITY_LOW)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setOngoing(true)
            .setSilent(true)
            .setUsesChronometer(true)
            .setContentIntent(contentPending)
            .addAction(0, "End Call", endPending)
            .build()

        var promoted = false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            try {
                startForeground(
                    NOTIF_ID_ACTIVE_CALL,
                    activeNotification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE or
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_PHONE_CALL,
                )
                promoted = true
            } catch (_: Exception) {
            }
            if (!promoted) {
                try {
                    startForeground(
                        NOTIF_ID_ACTIVE_CALL,
                        activeNotification,
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_MICROPHONE,
                    )
                    promoted = true
                } catch (_: Exception) {
                }
            }
        }
        if (!promoted) {
            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    startForeground(
                        NOTIF_ID_ACTIVE_CALL,
                        activeNotification,
                        ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
                    )
                } else {
                    startForeground(NOTIF_ID_ACTIVE_CALL, activeNotification)
                }
            } catch (_: Exception) {
            }
        }

        // Cancel incoming call notification AFTER startForeground switches ownership.
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        nm.cancel(NOTIF_ID_CALL)
    }

    private fun exitActiveCallMode() {
        inActiveCall = false
        stopRingback()
        releaseWakeLock()
        startQuietForeground()
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        nm.cancel(NOTIF_ID_ACTIVE_CALL)
        syncConnectionState()
    }

    private fun startRingback() {
        stopRingback()
        try {
            val sampleRate = RINGBACK_SAMPLE_RATE
            val toneSamples = (sampleRate * RINGBACK_TONE_MS) / 1000
            val silenceSamples = (sampleRate * RINGBACK_SILENCE_MS) / 1000
            val totalSamples = toneSamples + silenceSamples
            val fadeSamples = (sampleRate * 25) / 1000 // 25ms cosine fade-in/out
            val pcm = ShortArray(totalSamples)

            val twoPi = 2.0 * Math.PI
            val amplitude = 0.55 * 32767.0
            for (i in 0 until toneSamples) {
                val envelope = when {
                    i < fadeSamples -> 0.5 * (1.0 - kotlin.math.cos(Math.PI * i / fadeSamples))
                    i > toneSamples - fadeSamples -> {
                        val rem = (toneSamples - i).coerceAtLeast(0)
                        0.5 * (1.0 - kotlin.math.cos(Math.PI * rem / fadeSamples))
                    }
                    else -> 1.0
                }
                val t = i.toDouble() / sampleRate.toDouble()
                val mix = 0.5 * (kotlin.math.sin(twoPi * 440.0 * t) + kotlin.math.sin(twoPi * 480.0 * t))
                pcm[i] = (mix * amplitude * envelope).toInt().coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt()).toShort()
            }

            val attrs = AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                .build()
            val format = AudioFormat.Builder()
                .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                .setSampleRate(sampleRate)
                .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                .build()

            val bufferBytes = totalSamples * 2
            val track = AudioTrack.Builder()
                .setAudioAttributes(attrs)
                .setAudioFormat(format)
                .setBufferSizeInBytes(bufferBytes)
                .setTransferMode(AudioTrack.MODE_STATIC)
                .build()

            val written = track.write(pcm, 0, pcm.size)
            if (written == pcm.size) {
                track.setLoopPoints(0, totalSamples, -1)
                track.play()
                ringbackTrack = track
            } else {
                track.release()
            }
        } catch (_: Exception) {
            stopRingback()
        }
    }

    private fun stopRingback() {
        val track = ringbackTrack
        ringbackTrack = null
        if (track != null) {
            try {
                if (track.playState == AudioTrack.PLAYSTATE_PLAYING) {
                    track.stop()
                }
            } catch (_: Exception) {
            }
            try {
                track.release()
            } catch (_: Exception) {
            }
        }
    }

    private fun acquireWakeLock() {
        if (wakeLock?.isHeld == true) return
        try {
            val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
            wakeLock = pm.newWakeLock(
                PowerManager.PARTIAL_WAKE_LOCK,
                "voidchat:active_call",
            ).apply {
                setReferenceCounted(false)
                acquire(ACTIVE_CALL_WAKELOCK_MS)
            }
        } catch (_: Exception) {
        }
    }

    private fun releaseWakeLock() {
        try {
            wakeLock?.let { if (it.isHeld) it.release() }
        } catch (_: Exception) {
        }
        wakeLock = null
    }

    private fun handleAcceptAction(callId: String?, rawJson: String?) {
        stopRingingAndCancelCallNotification()
        if (!rawJson.isNullOrBlank()) {
            val wrapped = try {
                JSONObject(rawJson).put("action", "accept").toString()
            } catch (_: Exception) {
                rawJson
            }
            VoidCallPrefs.setPendingCallJson(this, wrapped)
        }
        val launchIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                Intent.FLAG_ACTIVITY_SINGLE_TOP or
                Intent.FLAG_ACTIVITY_CLEAR_TOP
            putExtra(EXTRA_CALL_ACTION, "accept")
            if (!rawJson.isNullOrBlank()) putExtra(EXTRA_CALL_JSON, rawJson)
            putExtra(EXTRA_CALL_ID, callId)
        }
        startActivity(launchIntent)
    }

    private fun handleDeclineAction(callId: String?) {
        stopRingingAndCancelCallNotification()
        if (callId.isNullOrBlank()) return
        val frame = JSONObject()
            .put("type", "call.decline")
            .put("callId", callId)
            .put("reason", "declined")
            .toString()

        val ws = activeSocket
        if (ws != null) {
            ws.send(frame)
            return
        }

        worker.execute {
            val baseUrl = VoidCallPrefs.getBaseUrl(this) ?: return@execute
            val token = VoidCallPrefs.getAccessToken(this) ?: refreshTokensSync(baseUrl) ?: return@execute
            val req = Request.Builder().url(toWsUrl(baseUrl, token)).build()
            httpClient.newWebSocket(req, object : WebSocketListener() {
                override fun onOpen(webSocket: WebSocket, response: Response) {
                    webSocket.send(frame)
                    webSocket.close(1000, "declined")
                }
            })
        }
    }

    private fun startRinging() {
        stopRingingOnly()
        try {
            val uri = RingtoneManager.getDefaultUri(RingtoneManager.TYPE_RINGTONE)
                ?: RingtoneManager.getDefaultUri(RingtoneManager.TYPE_NOTIFICATION)
            ringtone = RingtoneManager.getRingtone(this, uri)?.apply {
                audioAttributes = AudioAttributes.Builder()
                    .setUsage(AudioAttributes.USAGE_NOTIFICATION_RINGTONE)
                    .setContentType(AudioAttributes.CONTENT_TYPE_SONIFICATION)
                    .build()
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                    isLooping = true
                }
                play()
            }
        } catch (_: Exception) {
            // Silent fallback if ringtone unavailable.
        }

        try {
            val v = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                (getSystemService(Context.VIBRATOR_MANAGER_SERVICE) as VibratorManager).defaultVibrator
            } else {
                @Suppress("DEPRECATION")
                getSystemService(Context.VIBRATOR_SERVICE) as Vibrator
            }
            vibrator = v
            val pattern = longArrayOf(0, 800, 600, 800, 600)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                v.vibrate(VibrationEffect.createWaveform(pattern, 0))
            } else {
                @Suppress("DEPRECATION")
                v.vibrate(pattern, 0)
            }
        } catch (_: Exception) {
            // Ignore vibration failures.
        }
    }

    private fun stopRingingOnly() {
        try {
            ringtone?.stop()
        } catch (_: Exception) {
        }
        ringtone = null
        try {
            vibrator?.cancel()
        } catch (_: Exception) {
        }
        vibrator = null
    }

    private fun stopRingingAndCancelCallNotification() {
        val dismissedId = activeIncomingCallId
        activeIncomingCallId = null
        activeIncomingCallJson = null
        activeIncomingIsGroup = false
        stopRingingOnly()

        if (!inActiveCall) {
            // Switch foreground ownership back to the quiet background notification
            // BEFORE cancelling NOTIF_ID_CALL, otherwise Android ignores the cancel.
            startQuietForeground()
        }

        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        nm.cancel(NOTIF_ID_CALL)

        val dismissIntent = Intent(ACTION_DISMISS_INCOMING_UI).apply {
            setPackage(packageName)
            if (dismissedId != null) putExtra(EXTRA_CALL_ID, dismissedId)
        }
        sendBroadcast(dismissIntent)
    }

    private fun startQuietForeground() {
        val notification = buildBackgroundNotification()
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    NOTIF_ID_BG,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
                )
            } else {
                startForeground(NOTIF_ID_BG, notification)
            }
        } catch (_: Exception) {
            // Android 14+ background restriction fallback.
        }
    }

    private fun buildBackgroundNotification(): Notification {
        val openIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP
        }
        val contentPending = PendingIntent.getActivity(
            this,
            99,
            openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )
        return NotificationCompat.Builder(this, CHANNEL_BACKGROUND)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle("VoidChat")
            .setContentText("Ready for encrypted calls")
            .setPriority(NotificationCompat.PRIORITY_MIN)
            .setVisibility(NotificationCompat.VISIBILITY_SECRET)
            .setOngoing(true)
            .setSilent(true)
            .setContentIntent(contentPending)
            .build()
    }

    private fun postMissedCallNotification(callId: String, rawCallJson: String) {
        val parsed = try {
            JSONObject(rawCallJson)
        } catch (_: Exception) {
            return
        }
        val isVideo = parsed.optString("mediaType", "audio") == "video"
        val callerObj = parsed.optJSONObject("caller")
        val displayName = callerObj?.optString("displayName")?.takeIf { it.isNotBlank() }
            ?: callerObj?.optString("username")?.takeIf { it.isNotBlank() }
            ?: "Unknown caller"
        val username = callerObj?.optString("username")?.takeIf { it.isNotBlank() } ?: ""
        val body = if (username.isNotBlank()) "$displayName (@$username)" else displayName

        val openIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
        }
        val pendingId = NOTIF_ID_MISSED_BASE + (callId.hashCode() and 0x7FFF)
        val contentPending = PendingIntent.getActivity(
            this,
            pendingId,
            openIntent,
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
        )

        val notification = NotificationCompat.Builder(this, CHANNEL_MISSED_CALLS)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(if (isVideo) "Missed video call" else "Missed voice call")
            .setContentText(body)
            .setCategory(NotificationCompat.CATEGORY_MISSED_CALL)
            .setPriority(NotificationCompat.PRIORITY_DEFAULT)
            .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)
            .setAutoCancel(true)
            .setContentIntent(contentPending)
            .build()

        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        nm.notify(pendingId, notification)
    }

    private fun ensureChannels() {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager

        val bg = NotificationChannel(
            CHANNEL_BACKGROUND,
            "VoidChat Background Connection",
            NotificationManager.IMPORTANCE_MIN,
        ).apply {
            setShowBadge(false)
            setSound(null, null)
            enableVibration(false)
        }

        val calls = NotificationChannel(
            CHANNEL_CALLS,
            "Incoming Calls",
            NotificationManager.IMPORTANCE_HIGH,
        ).apply {
            setShowBadge(true)
            lockscreenVisibility = Notification.VISIBILITY_PUBLIC
            enableVibration(true)
            setSound(null, null)
        }

        val active = NotificationChannel(
            CHANNEL_ACTIVE_CALL,
            "Active Calls",
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            setShowBadge(false)
            setSound(null, null)
            enableVibration(false)
        }

        val missed = NotificationChannel(
            CHANNEL_MISSED_CALLS,
            "Missed Calls",
            NotificationManager.IMPORTANCE_DEFAULT,
        ).apply {
            setShowBadge(true)
            lockscreenVisibility = Notification.VISIBILITY_PUBLIC
            enableVibration(true)
        }

        nm.createNotificationChannel(bg)
        nm.createNotificationChannel(calls)
        nm.createNotificationChannel(active)
        nm.createNotificationChannel(missed)
    }

    private fun toWsUrl(baseUrl: String, token: String): String {
        val clean = baseUrl.trimEnd('/')
        val wsBase = when {
            clean.startsWith("https://") -> "wss://" + clean.removePrefix("https://")
            clean.startsWith("http://") -> "ws://" + clean.removePrefix("http://")
            else -> "ws://$clean"
        }
        val encoded = URLEncoder.encode(token, "UTF-8")
        return "$wsBase/ws?token=$encoded&mode=background"
    }
}
