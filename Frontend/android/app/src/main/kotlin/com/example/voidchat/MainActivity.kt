package com.example.voidchat

import android.content.Intent
import android.os.Build
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    companion object {
        private const val UPDATER_CHANNEL = "voidchat/updater"
        private const val CALLS_CHANNEL = "voidchat/calls"
    }

    private var callsChannel: MethodChannel? = null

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

                    else -> result.notImplemented()
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val pending = VoidCallPrefs.consumePendingCallJson(this)
        if (!pending.isNullOrBlank()) {
            callsChannel?.invokeMethod("onPendingCall", pending)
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
