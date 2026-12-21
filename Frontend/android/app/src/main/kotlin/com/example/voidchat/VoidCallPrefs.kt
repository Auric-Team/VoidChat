package com.example.voidchat

import android.content.Context
import android.content.SharedPreferences

/**
 * Shared preferences backing VoidChat's native closed-app WebSocket call service.
 * Kept MODE_PRIVATE inside app-private storage.
 */
object VoidCallPrefs {
    private const val PREFS_NAME = "voidchat_call_service"
    private const val KEY_BASE_URL = "base_url"
    private const val KEY_ACCESS_TOKEN = "access_token"
    private const val KEY_REFRESH_TOKEN = "refresh_token"
    private const val KEY_UI_FOREGROUND = "ui_foreground"
    private const val KEY_PENDING_CALL_JSON = "pending_call_json"
    private const val KEY_TOKENS_ROTATED_BY_SERVICE = "tokens_rotated_by_service"

    private fun prefs(context: Context): SharedPreferences =
        context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)

    fun saveConfig(
        context: Context,
        baseUrl: String,
        accessToken: String,
        refreshToken: String,
    ) {
        prefs(context).edit()
            .putString(KEY_BASE_URL, baseUrl.trimEnd('/'))
            .putString(KEY_ACCESS_TOKEN, accessToken)
            .putString(KEY_REFRESH_TOKEN, refreshToken)
            .putBoolean(KEY_TOKENS_ROTATED_BY_SERVICE, false)
            .apply()
    }

    fun updateTokens(context: Context, accessToken: String, refreshToken: String) {
        prefs(context).edit()
            .putString(KEY_ACCESS_TOKEN, accessToken)
            .putString(KEY_REFRESH_TOKEN, refreshToken)
            .putBoolean(KEY_TOKENS_ROTATED_BY_SERVICE, true)
            .apply()
    }

    /**
     * Returns tokens rotated by [VoidCallService] exactly once and resets the
     * dirty flag so stale cached tokens never overwrite Flutter's TokenStore.
     */
    fun consumeRotatedServiceTokens(context: Context): Pair<String, String>? {
        val sp = prefs(context)
        if (!sp.getBoolean(KEY_TOKENS_ROTATED_BY_SERVICE, false)) return null
        val access = sp.getString(KEY_ACCESS_TOKEN, null)
        val refresh = sp.getString(KEY_REFRESH_TOKEN, null)
        sp.edit().putBoolean(KEY_TOKENS_ROTATED_BY_SERVICE, false).apply()
        if (access.isNullOrBlank() || refresh.isNullOrBlank()) return null
        return access to refresh
    }

    fun clearAuth(context: Context) {
        prefs(context).edit()
            .remove(KEY_ACCESS_TOKEN)
            .remove(KEY_REFRESH_TOKEN)
            .remove(KEY_PENDING_CALL_JSON)
            .putBoolean(KEY_TOKENS_ROTATED_BY_SERVICE, false)
            .apply()
    }

    fun setUiForeground(context: Context, foreground: Boolean) {
        prefs(context).edit()
            .putBoolean(KEY_UI_FOREGROUND, foreground)
            .apply()
    }

    fun isUiForeground(context: Context): Boolean =
        prefs(context).getBoolean(KEY_UI_FOREGROUND, false)

    fun getBaseUrl(context: Context): String? =
        prefs(context).getString(KEY_BASE_URL, null)

    fun getAccessToken(context: Context): String? =
        prefs(context).getString(KEY_ACCESS_TOKEN, null)

    fun getRefreshToken(context: Context): String? =
        prefs(context).getString(KEY_REFRESH_TOKEN, null)

    fun hasCredentials(context: Context): Boolean =
        !getBaseUrl(context).isNullOrBlank() &&
            (!getAccessToken(context).isNullOrBlank() || !getRefreshToken(context).isNullOrBlank())

    fun setPendingCallJson(context: Context, json: String) {
        prefs(context).edit()
            .putString(KEY_PENDING_CALL_JSON, json)
            .apply()
    }

    fun consumePendingCallJson(context: Context): String? {
        val sp = prefs(context)
        val raw = sp.getString(KEY_PENDING_CALL_JSON, null) ?: return null
        sp.edit().remove(KEY_PENDING_CALL_JSON).apply()
        return raw
    }
}
