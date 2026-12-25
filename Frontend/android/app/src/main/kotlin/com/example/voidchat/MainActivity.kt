package com.example.voidchat

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.graphics.Color
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.view.inputmethod.InputMethodManager
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.File
import java.io.FileInputStream

class MainActivity : FlutterActivity() {
    companion object {
        private const val UPDATER_CHANNEL = "voidchat/updater"
        private const val CALLS_CHANNEL = "voidchat/calls"
        private const val SKYDIVE_CHANNEL = "voidchat/skydive"
        private const val SKYDIVE_EVENTS_CHANNEL = "voidchat/skydive_events"
        private const val SKYDIVE_AUDIO_CHANNEL = "voidchat/skydive_audio"
    }

    private var callsChannel: MethodChannel? = null
    private var endCallReceiverRegistered = false
    private var wasStopped = false
    private val skydiveAudioPlayer = VoidSkydiveAudioPlayer()
    private var skydiveEventSink: EventChannel.EventSink? = null

    private val endCallReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.action == VoidCallService.ACTION_END_ACTIVE_CALL_UI) {
                callsChannel?.invokeMethod("onEndActiveCall", null)
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        skydiveAudioPlayer.attachContext(applicationContext)
        configureEdgeToEdge()
        handleCallLaunchIntent(intent, notifyChannel = false)
        val filter = IntentFilter(VoidCallService.ACTION_END_ACTIVE_CALL_UI)
        ContextCompat.registerReceiver(
            this,
            endCallReceiver,
            filter,
            ContextCompat.RECEIVER_NOT_EXPORTED,
        )
        endCallReceiverRegistered = true
    }

    override fun onStop() {
        wasStopped = true
        // Prevent Samsung/Android 16-17 HoneyBoard ghost IME insets (`mInputShown=true`,
        // `NO_SURFACE`) when returning from Recents or another app.
        clearGhostIme()
        super.onStop()
    }

    override fun onResume() {
        super.onResume()
        configureEdgeToEdge()
        if (wasStopped) {
            wasStopped = false
            clearGhostIme()
        }
        window.decorView.post {
            ViewCompat.requestApplyInsets(window.decorView)
        }
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) {
            window.decorView.post {
                ViewCompat.requestApplyInsets(window.decorView)
            }
        }
    }

    private fun configureEdgeToEdge() {
        WindowCompat.setDecorFitsSystemWindows(window, false)
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.VANILLA_ICE_CREAM) {
            @Suppress("DEPRECATION")
            window.statusBarColor = Color.TRANSPARENT
            @Suppress("DEPRECATION")
            window.navigationBarColor = Color.TRANSPARENT
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            window.isNavigationBarContrastEnforced = false
        }
        val isNight = (resources.configuration.uiMode and Configuration.UI_MODE_NIGHT_MASK) ==
            Configuration.UI_MODE_NIGHT_YES
        val controller = WindowInsetsControllerCompat(window, window.decorView)
        controller.isAppearanceLightStatusBars = !isNight
        controller.isAppearanceLightNavigationBars = !isNight
    }

    private fun clearGhostIme() {
        try {
            WindowInsetsControllerCompat(window, window.decorView)
                .hide(WindowInsetsCompat.Type.ime())
            val imm = getSystemService(Context.INPUT_METHOD_SERVICE) as? InputMethodManager
            window.decorView.windowToken?.let { token ->
                imm?.hideSoftInputFromWindow(token, 0)
            }
            window.decorView.clearFocus()
            window.decorView.post {
                ViewCompat.requestApplyInsets(window.decorView)
            }
        } catch (_: Exception) {
        }
    }

    override fun onDestroy() {
        if (endCallReceiverRegistered) {
            try {
                unregisterReceiver(endCallReceiver)
            } catch (_: Exception) {
            }
            endCallReceiverRegistered = false
        }
        VoidSkydiveAccessibilityService.eventSinkCallback = null
        skydiveEventSink = null
        skydiveAudioPlayer.stop()
        super.onDestroy()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        MethodChannel(messenger, UPDATER_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "canRequestPackageInstalls" -> {
                        val allowed = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                            packageManager.canRequestPackageInstalls()
                        } else {
                            true
                        }
                        result.success(allowed)
                    }

                    "getInstalledVersionCode" -> {
                        try {
                            val pkgInfo = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                                packageManager.getPackageInfo(
                                    packageName,
                                    PackageManager.PackageInfoFlags.of(0),
                                )
                            } else {
                                @Suppress("DEPRECATION")
                                packageManager.getPackageInfo(packageName, 0)
                            }
                            val code = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                                pkgInfo.longVersionCode
                            } else {
                                @Suppress("DEPRECATION")
                                pkgInfo.versionCode.toLong()
                            }
                            result.success(code)
                        } catch (e: Exception) {
                            result.error("VERSION_LOOKUP_FAILED", e.message, null)
                        }
                    }

                    "installApk" -> {
                        val path = call.argument<String>("path")
                        if (path.isNullOrBlank()) {
                            result.error("INVALID_PATH", "APK path is required.", null)
                            return@setMethodCallHandler
                        }
                        val file = File(path)
                        if (!file.exists()) {
                            result.error("FILE_NOT_FOUND", "APK file not found at $path.", null)
                            return@setMethodCallHandler
                        }
                        try {
                            installWithPackageInstaller(file)
                            result.success(true)
                        } catch (_: Exception) {
                            // Fallback to legacy FileProvider ACTION_VIEW if OEM blocks session.
                            try {
                                val uri = FileProvider.getUriForFile(
                                    this,
                                    "$packageName.fileprovider",
                                    file,
                                )
                                val intent = Intent(Intent.ACTION_VIEW).apply {
                                    setDataAndType(uri, "application/vnd.android.package-archive")
                                    addFlags(
                                        Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                            Intent.FLAG_ACTIVITY_NEW_TASK,
                                    )
                                }
                                startActivity(intent)
                                result.success(true)
                            } catch (e: Exception) {
                                result.error("INSTALL_FAILED", e.message, null)
                            }
                        }
                    }

                    else -> result.notImplemented()
                }
            }

        callsChannel = MethodChannel(messenger, CALLS_CHANNEL).also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "configureService" -> {
                        val baseUrl = call.argument<String>("baseUrl").orEmpty()
                        val accessToken = call.argument<String>("accessToken").orEmpty()
                        val refreshToken = call.argument<String>("refreshToken").orEmpty()
                        if (baseUrl.isNotBlank() && refreshToken.isNotBlank()) {
                            VoidCallPrefs.saveConfig(this, baseUrl, accessToken, refreshToken)
                            startCallService(VoidCallService.ACTION_SYNC)
                        }
                        result.success(true)
                    }

                    "stopService" -> {
                        VoidCallPrefs.clearAuth(this)
                        startCallService(VoidCallService.ACTION_STOP)
                        result.success(true)
                    }

                    "setUiForeground" -> {
                        val foreground = call.argument<Boolean>("foreground") ?: true
                        VoidCallPrefs.setUiForeground(this, foreground)
                        if (VoidCallPrefs.hasCredentials(this)) {
                            startCallService(VoidCallService.ACTION_SYNC)
                        }
                        result.success(true)
                    }

                    "consumePendingCall" -> {
                        val raw = VoidCallPrefs.consumePendingCallJson(this)
                        result.success(raw)
                    }

                    "getServiceTokens" -> {
                        val rotated = VoidCallPrefs.consumeRotatedServiceTokens(this)
                        if (rotated != null) {
                            result.success(
                                mapOf(
                                    "accessToken" to rotated.first,
                                    "refreshToken" to rotated.second,
                                ),
                            )
                        } else {
                            result.success(null)
                        }
                    }

                    "dismissIncomingCall" -> {
                        val callId = call.argument<String>("callId")
                        val intent = Intent(this, VoidCallService::class.java).apply {
                            action = VoidCallService.ACTION_DISMISS
                            if (!callId.isNullOrBlank()) {
                                putExtra(VoidCallService.EXTRA_CALL_ID, callId)
                            }
                        }
                        try {
                            startService(intent)
                        } catch (_: Exception) {
                        }
                        result.success(true)
                    }

                    "enterActiveCallMode" -> {
                        val peerName = call.argument<String>("peerName") ?: "VoidChat call"
                        val mediaType = call.argument<String>("mediaType") ?: "audio"
                        val intent = Intent(this, VoidCallService::class.java).apply {
                            action = VoidCallService.ACTION_ENTER_ACTIVE_CALL
                            putExtra(VoidCallService.EXTRA_PEER_NAME, peerName)
                            putExtra(VoidCallService.EXTRA_MEDIA_TYPE, mediaType)
                        }
                        try {
                            ContextCompat.startForegroundService(this, intent)
                        } catch (_: Exception) {
                        }
                        result.success(true)
                    }

                    "exitActiveCallMode" -> {
                        startCallService(VoidCallService.ACTION_EXIT_ACTIVE_CALL)
                        result.success(true)
                    }

                    "startRingback" -> {
                        startCallService(VoidCallService.ACTION_START_RINGBACK)
                        result.success(true)
                    }

                    "stopRingback" -> {
                        startCallService(VoidCallService.ACTION_STOP_RINGBACK)
                        result.success(true)
                    }

                    else -> result.notImplemented()
                }
            }
        }

        // --- VoidChat Skydive Native Accessibility + Overlay + Audio Channels ---
        EventChannel(messenger, SKYDIVE_EVENTS_CHANNEL).setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    skydiveEventSink = events
                    VoidSkydiveAccessibilityService.eventSinkCallback = { payload ->
                        runOnUiThread {
                            try {
                                skydiveEventSink?.success(payload)
                            } catch (_: Exception) {
                            }
                        }
                    }
                }

                override fun onCancel(arguments: Any?) {
                    VoidSkydiveAccessibilityService.eventSinkCallback = null
                    skydiveEventSink = null
                }
            },
        )

        MethodChannel(messenger, SKYDIVE_AUDIO_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "enqueuePcm16" -> {
                    val bytes = call.argument<ByteArray>("bytes")
                    if (bytes != null) {
                        skydiveAudioPlayer.enqueuePcm16(bytes)
                    }
                    result.success(true)
                }

                "flush" -> {
                    skydiveAudioPlayer.flush()
                    result.success(true)
                }

                "setVoiceSessionActive" -> {
                    val active = call.argument<Boolean>("active") ?: false
                    skydiveAudioPlayer.setVoiceSessionActive(active)
                    result.success(true)
                }

                "stop" -> {
                    skydiveAudioPlayer.stop()
                    result.success(true)
                }

                else -> result.notImplemented()
            }
        }

        MethodChannel(messenger, SKYDIVE_CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "getStatus" -> {
                    val component = ComponentName(
                        packageName,
                        VoidSkydiveAccessibilityService::class.java.name,
                    ).flattenToString()
                    result.success(
                        mapOf(
                            "platform" to "android",
                            "sdkInt" to Build.VERSION.SDK_INT,
                            "accessibilityConnected" to (VoidSkydiveAccessibilityService.instance != null),
                            "componentName" to component,
                            "packageName" to packageName,
                            "supportsScreenshot" to (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R),
                        ),
                    )
                }

                "openAccessibilitySettings" -> {
                    try {
                        val intent = Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS).apply {
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(intent)
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("SETTINGS_ERROR", e.message, null)
                    }
                }

                "openAppDetailsSettings" -> {
                    try {
                        val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                            data = Uri.fromParts("package", packageName, null)
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(intent)
                        result.success(true)
                    } catch (e: Exception) {
                        result.error("SETTINGS_ERROR", e.message, null)
                    }
                }

                "captureScreen" -> {
                    val svc = VoidSkydiveAccessibilityService.instance
                    if (svc == null) {
                        result.success(mapOf("ok" to false, "error" to "accessibility_not_connected"))
                        return@setMethodCallHandler
                    }
                    val includeSom = call.argument<Boolean>("includeSomBadges") ?: false
                    val maxLongEdge = call.argument<Int>("maxLongEdge") ?: 1080
                    val jpegQuality = call.argument<Int>("jpegQuality") ?: 72
                    svc.captureScreen(includeSom, maxLongEdge, jpegQuality) { payload ->
                        result.success(payload)
                    }
                }

                "getAxSnapshot" -> {
                    val svc = VoidSkydiveAccessibilityService.instance
                    if (svc == null) {
                        result.success(mapOf("ok" to false, "error" to "accessibility_not_connected"))
                        return@setMethodCallHandler
                    }
                    result.success(svc.getAxSnapshot())
                }

                "executeAction" -> {
                    val svc = VoidSkydiveAccessibilityService.instance
                    if (svc == null) {
                        result.success(mapOf("ok" to false, "error" to "accessibility_not_connected"))
                        return@setMethodCallHandler
                    }
                    @Suppress("UNCHECKED_CAST")
                    val argsMap = (call.arguments as? Map<String, Any?>) ?: emptyMap()
                    svc.executeAction(argsMap) { payload ->
                        result.success(payload)
                    }
                }

                "setDrivingMode" -> {
                    val driving = call.argument<Boolean>("driving") ?: false
                    VoidSkydiveAccessibilityService.instance?.setDrivingMode(driving)
                    result.success(true)
                }

                "showHud" -> {
                    val status = call.argument<String>("status") ?: "Skydive"
                    val detail = call.argument<String>("detail") ?: "Ready"
                    val active = call.argument<Boolean>("active") ?: true
                    VoidSkydiveAccessibilityService.instance?.showHud(status, detail, active)
                    result.success(true)
                }

                "hideHud" -> {
                    VoidSkydiveAccessibilityService.instance?.hideHud()
                    result.success(true)
                }

                "showConfirmOverlay" -> {
                    val confirmId = call.argument<String>("confirmId").orEmpty()
                    val summary = call.argument<String>("summary").orEmpty()
                    VoidSkydiveAccessibilityService.instance?.showConfirmOverlay(confirmId, summary)
                    result.success(true)
                }

                "hideConfirmOverlay" -> {
                    VoidSkydiveAccessibilityService.instance?.hideConfirmOverlay()
                    result.success(true)
                }

                "drawOverlayMark" -> {
                    @Suppress("UNCHECKED_CAST")
                    val argsMap = (call.arguments as? Map<String, Any?>) ?: emptyMap()
                    VoidSkydiveAccessibilityService.instance?.drawOverlayMark(argsMap)
                    result.success(true)
                }

                "clearDrawings" -> {
                    VoidSkydiveAccessibilityService.instance?.clearDrawings()
                    result.success(true)
                }

                "startForegroundKeepAlive" -> {
                    val status = call.argument<String>("status") ?: "Active"
                    val task = call.argument<String>("task") ?: ""
                    val voiceActive = call.argument<Boolean>("voiceActive") ?: false
                    val intent = Intent(this, VoidSkydiveForegroundService::class.java).apply {
                        action = VoidSkydiveForegroundService.ACTION_START
                        putExtra(VoidSkydiveForegroundService.EXTRA_STATUS, status)
                        putExtra(VoidSkydiveForegroundService.EXTRA_TASK, task)
                        putExtra(VoidSkydiveForegroundService.EXTRA_VOICE_ACTIVE, voiceActive)
                    }
                    try {
                        ContextCompat.startForegroundService(this, intent)
                        result.success(true)
                    } catch (e: Exception) {
                        result.success(false)
                    }
                }

                "stopForegroundKeepAlive" -> {
                    val intent = Intent(this, VoidSkydiveForegroundService::class.java).apply {
                        action = VoidSkydiveForegroundService.ACTION_STOP
                    }
                    try {
                        startService(intent)
                    } catch (_: Exception) {
                    }
                    result.success(true)
                }

                else -> result.notImplemented()
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleCallLaunchIntent(intent, notifyChannel = true)
    }

    private fun handleCallLaunchIntent(source: Intent?, notifyChannel: Boolean) {
        val callAction = source?.getStringExtra(VoidCallService.EXTRA_CALL_ACTION)
        val rawCallJson = source?.getStringExtra(VoidCallService.EXTRA_CALL_JSON)

        if (!callAction.isNullOrBlank() && !rawCallJson.isNullOrBlank()) {
            // Immediately stop ringtone and cancel incoming-call notification.
            startCallService(VoidCallService.ACTION_STOP_RINGING)

            val wrapped = try {
                JSONObject(rawCallJson).put("action", callAction).toString()
            } catch (_: Exception) {
                rawCallJson
            }

            if (notifyChannel && callsChannel != null) {
                callsChannel?.invokeMethod("onPendingCall", wrapped)
            } else {
                VoidCallPrefs.setPendingCallJson(this, wrapped)
            }
            source.removeExtra(VoidCallService.EXTRA_CALL_ACTION)
            source.removeExtra(VoidCallService.EXTRA_CALL_JSON)
            return
        }

        if (notifyChannel) {
            val pending = VoidCallPrefs.consumePendingCallJson(this)
            if (!pending.isNullOrBlank()) {
                callsChannel?.invokeMethod("onPendingCall", pending)
            }
        }
    }

    private fun installWithPackageInstaller(file: File) {
        val installer = packageManager.packageInstaller
        val params = PackageInstaller.SessionParams(
            PackageInstaller.SessionParams.MODE_FULL_INSTALL,
        ).apply {
            setAppPackageName(packageName)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                setInstallReason(PackageManager.INSTALL_REASON_USER)
            }
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
            }
        }

        val sessionId = installer.createSession(params)
        val session = installer.openSession(sessionId)
        try {
            session.openWrite("voidchat_update.apk", 0, file.length()).use { out ->
                FileInputStream(file).use { input ->
                    val buffer = ByteArray(64 * 1024)
                    while (true) {
                        val read = input.read(buffer)
                        if (read <= 0) break
                        out.write(buffer, 0, read)
                    }
                }
                session.fsync(out)
            }

            val callbackIntent = Intent(this, UpdateInstallReceiver::class.java).apply {
                setPackage(packageName)
            }
            val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE
            } else {
                PendingIntent.FLAG_UPDATE_CURRENT
            }
            val pendingIntent = PendingIntent.getBroadcast(
                this,
                sessionId,
                callbackIntent,
                flags,
            )
            session.commit(pendingIntent.intentSender)
        } catch (e: Exception) {
            try {
                session.abandon()
            } catch (_: Exception) {
            }
            throw e
        } finally {
            session.close()
        }
    }

    private fun startCallService(action: String) {
        val intent = Intent(this, VoidCallService::class.java).apply {
            this.action = action
        }
        try {
            if (action == VoidCallService.ACTION_STOP) {
                startService(intent)
            } else {
                ContextCompat.startForegroundService(this, intent)
            }
        } catch (_: Exception) {
            // Ignore background start restriction exceptions gracefully.
        }
    }
}
