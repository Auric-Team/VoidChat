package com.example.voidchat

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.File
import java.io.FileInputStream

class MainActivity : FlutterActivity() {
    companion object {
        private const val UPDATER_CHANNEL = "voidchat/updater"
        private const val CALLS_CHANNEL = "voidchat/calls"
    }

    private var callsChannel: MethodChannel? = null
    private var endCallReceiverRegistered = false

    private val endCallReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.action == VoidCallService.ACTION_END_ACTIVE_CALL_UI) {
                callsChannel?.invokeMethod("onEndActiveCall", null)
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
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

    override fun onDestroy() {
        if (endCallReceiverRegistered) {
            try {
                unregisterReceiver(endCallReceiver)
            } catch (_: Exception) {
            }
            endCallReceiverRegistered = false
        }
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
