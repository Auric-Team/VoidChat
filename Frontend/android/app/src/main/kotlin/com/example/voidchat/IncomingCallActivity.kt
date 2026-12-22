package com.example.voidchat

import android.animation.ValueAnimator
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.ColorFilter
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PixelFormat
import android.graphics.RectF
import android.graphics.Typeface
import android.graphics.drawable.Drawable
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Bundle
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.view.animation.AccelerateDecelerateInterpolator
import android.widget.FrameLayout
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView
import androidx.core.content.ContextCompat
import androidx.core.view.ViewCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import android.app.Activity
import android.app.KeyguardManager
import org.json.JSONObject

/**
 * Full-screen OLED monochrome incoming call screen shown over the lock screen
 * when a WebRTC `call.incoming` frame arrives while VoidChat is backgrounded.
 */
class IncomingCallActivity : Activity() {
    private var currentCallId: String = ""
    private var currentCallJson: String = ""
    private var pulseAnimator: ValueAnimator? = null
    private var receiverRegistered = false

    private val dismissReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) {
            if (intent.action != VoidCallService.ACTION_DISMISS_INCOMING_UI) return
            val targetId = intent.getStringExtra(VoidCallService.EXTRA_CALL_ID)
            if (targetId.isNullOrBlank() || targetId == currentCallId) {
                finishAndRemoveTask()
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        configureLockScreenWindow()
        parseIntent(intent)
        setContentView(buildUi())

        val filter = IntentFilter(VoidCallService.ACTION_DISMISS_INCOMING_UI)
        ContextCompat.registerReceiver(
            this,
            dismissReceiver,
            filter,
            ContextCompat.RECEIVER_NOT_EXPORTED,
        )
        receiverRegistered = true
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        parseIntent(intent)
        setContentView(buildUi())
    }

    override fun onDestroy() {
        pulseAnimator?.cancel()
        pulseAnimator = null
        if (receiverRegistered) {
            try {
                unregisterReceiver(dismissReceiver)
            } catch (_: Exception) {
                // Already unregistered.
            }
            receiverRegistered = false
        }
        super.onDestroy()
    }

    @Suppress("DEPRECATION")
    private fun configureLockScreenWindow() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O_MR1) {
            setShowWhenLocked(true)
            setTurnScreenOn(true)
            val km = getSystemService(Context.KEYGUARD_SERVICE) as? KeyguardManager
            km?.requestDismissKeyguard(this, null)
        } else {
            window.addFlags(
                WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                    WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON or
                    WindowManager.LayoutParams.FLAG_DISMISS_KEYGUARD,
            )
        }
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        WindowCompat.setDecorFitsSystemWindows(window, false)
        window.statusBarColor = Color.BLACK
        window.navigationBarColor = Color.BLACK
        WindowInsetsControllerCompat(window, window.decorView).apply {
            isAppearanceLightStatusBars = false
            isAppearanceLightNavigationBars = false
        }
    }

    private fun parseIntent(source: Intent?) {
        currentCallJson = source?.getStringExtra(VoidCallService.EXTRA_CALL_JSON) ?: "{}"
        currentCallId = try {
            JSONObject(currentCallJson).optString("callId", "")
        } catch (_: Exception) {
            ""
        }
    }

    private fun buildUi(): View {
        val parsed = try {
            JSONObject(currentCallJson)
        } catch (_: Exception) {
            JSONObject()
        }
        val mediaType = parsed.optString("mediaType", "audio")
        val isVideo = mediaType == "video"
        val caller = parsed.optJSONObject("caller")
        val displayName = caller?.optString("displayName")?.takeIf { it.isNotBlank() }
            ?: caller?.optString("username")?.takeIf { it.isNotBlank() }
            ?: "Unknown caller"
        val username = caller?.optString("username")?.takeIf { it.isNotBlank() } ?: ""
        val initials = computeInitials(displayName)

        val root = FrameLayout(this).apply {
            setBackgroundColor(Color.BLACK)
        }

        val content = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(dp(24), dp(52), dp(24), dp(48))
        }

        ViewCompat.setOnApplyWindowInsetsListener(content) { v, insets ->
            val bars = insets.getInsets(WindowInsetsCompat.Type.systemBars())
            v.setPadding(dp(24), bars.top + dp(36), dp(24), bars.bottom + dp(40))
            insets
        }

        // Top call-type micro-caps label.
        val typeLabel = TextView(this).apply {
            text = if (isVideo) "INCOMING VIDEO CALL" else "INCOMING VOICE CALL"
            setTextColor(Color.parseColor("#8E8E93"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 11.5f)
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            letterSpacing = 0.18f
            gravity = Gravity.CENTER
        }
        content.addView(
            typeLabel,
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT,
            ),
        )

        content.addView(spacer(1f))

        // Concentric monochrome hairline rings + monogram badge.
        val ringContainer = FrameLayout(this).apply {
            clipChildren = false
            clipToPadding = false
        }
        val ringSize = dp(248)
        val outerRing = View(this).apply {
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(Color.TRANSPARENT)
                setStroke(dp(1), Color.parseColor("#242424"))
            }
        }
        val innerRing = View(this).apply {
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(Color.TRANSPARENT)
                setStroke(dp(1), Color.parseColor("#2F2F2F"))
            }
        }
        val avatarSize = dp(116)
        val avatar = TextView(this).apply {
            text = initials
            setTextColor(Color.parseColor("#F5F5F5"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 36f)
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            gravity = Gravity.CENTER
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(Color.parseColor("#141414"))
                setStroke(dp(1), Color.parseColor("#333333"))
            }
        }

        ringContainer.addView(
            outerRing,
            FrameLayout.LayoutParams(ringSize, ringSize, Gravity.CENTER),
        )
        ringContainer.addView(
            innerRing,
            FrameLayout.LayoutParams(dp(178), dp(178), Gravity.CENTER),
        )
        ringContainer.addView(
            avatar,
            FrameLayout.LayoutParams(avatarSize, avatarSize, Gravity.CENTER),
        )
        content.addView(
            ringContainer,
            LinearLayout.LayoutParams(ringSize, ringSize),
        )

        startRingPulse(outerRing, innerRing)

        // Caller identity.
        val nameView = TextView(this).apply {
            text = displayName
            setTextColor(Color.parseColor("#F5F5F5"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 28f)
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            letterSpacing = -0.02f
            gravity = Gravity.CENTER
            maxLines = 1
        }
        content.addView(
            nameView,
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                LinearLayout.LayoutParams.WRAP_CONTENT,
            ).apply { topMargin = dp(24) },
        )

        if (username.isNotEmpty()) {
            val handleView = TextView(this).apply {
                text = "@$username"
                setTextColor(Color.parseColor("#8E8E93"))
                setTextSize(TypedValue.COMPLEX_UNIT_SP, 15f)
                gravity = Gravity.CENTER
                maxLines = 1
            }
            content.addView(
                handleView,
                LinearLayout.LayoutParams(
                    LinearLayout.LayoutParams.MATCH_PARENT,
                    LinearLayout.LayoutParams.WRAP_CONTENT,
                ).apply { topMargin = dp(4) },
            )
        }

        // Security pill.
        val pill = TextView(this).apply {
            text = "END-TO-END ENCRYPTED · WEBRTC"
            setTextColor(Color.parseColor("#8E8E93"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 10.5f)
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            letterSpacing = 0.10f
            setPadding(dp(14), dp(7), dp(14), dp(7))
            background = GradientDrawable().apply {
                shape = GradientDrawable.RECTANGLE
                cornerRadius = dp(999).toFloat()
                setColor(Color.parseColor("#0C0C0C"))
                setStroke(dp(1), Color.parseColor("#242424"))
            }
        }
        content.addView(
            pill,
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT,
            ).apply { topMargin = dp(18) },
        )

        content.addView(spacer(1.2f))

        // Bottom controls row.
        val actionsRow = LinearLayout(this).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER
        }

        val declineControl = buildCircleAction(
            label = "Decline",
            backgroundColor = Color.parseColor("#EF4444"),
            icon = CallGlyphDrawable(CallGlyphType.HANG_UP, Color.WHITE),
        ) {
            dispatchServiceAction(VoidCallService.ACTION_DECLINE)
            finishAndRemoveTask()
        }

        val acceptControl = buildCircleAction(
            label = "Accept",
            backgroundColor = Color.parseColor("#F5F5F5"),
            icon = CallGlyphDrawable(
                if (isVideo) CallGlyphType.VIDEO else CallGlyphType.PHONE,
                Color.parseColor("#0A0A0A"),
            ),
        ) {
            dispatchServiceAction(VoidCallService.ACTION_STOP_RINGING)
            val mainIntent = Intent(this, MainActivity::class.java).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or
                    Intent.FLAG_ACTIVITY_SINGLE_TOP or
                    Intent.FLAG_ACTIVITY_CLEAR_TOP
                putExtra(VoidCallService.EXTRA_CALL_ACTION, "accept")
                putExtra(VoidCallService.EXTRA_CALL_JSON, currentCallJson)
                putExtra(VoidCallService.EXTRA_CALL_ID, currentCallId)
            }
            startActivity(mainIntent)
            finishAndRemoveTask()
        }

        actionsRow.addView(declineControl)
        actionsRow.addView(View(this), LinearLayout.LayoutParams(dp(72), 1))
        actionsRow.addView(acceptControl)

        content.addView(
            actionsRow,
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT,
            ),
        )

        root.addView(
            content,
            FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT,
            ),
        )
        return root
    }

    private fun buildCircleAction(
        label: String,
        backgroundColor: Int,
        icon: Drawable,
        onClick: () -> Unit,
    ): LinearLayout {
        val wrapper = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            isClickable = true
            isFocusable = true
            setOnClickListener { onClick() }
        }

        val circle = FrameLayout(this).apply {
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(backgroundColor)
            }
        }
        val iconView = ImageView(this).apply {
            setImageDrawable(icon)
        }
        circle.addView(
            iconView,
            FrameLayout.LayoutParams(dp(28), dp(28), Gravity.CENTER),
        )

        val textView = TextView(this).apply {
            text = label
            setTextColor(Color.parseColor("#A1A1AA"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f)
            typeface = Typeface.create("sans-serif-medium", Typeface.NORMAL)
            gravity = Gravity.CENTER
        }

        wrapper.addView(circle, LinearLayout.LayoutParams(dp(70), dp(70)))
        wrapper.addView(
            textView,
            LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.WRAP_CONTENT,
                LinearLayout.LayoutParams.WRAP_CONTENT,
            ).apply { topMargin = dp(10) },
        )
        return wrapper
    }

    private fun startRingPulse(outer: View, inner: View) {
        pulseAnimator?.cancel()
        pulseAnimator = ValueAnimator.ofFloat(0f, 1f).apply {
            duration = 1900L
            repeatCount = ValueAnimator.INFINITE
            repeatMode = ValueAnimator.REVERSE
            interpolator = AccelerateDecelerateInterpolator()
            addUpdateListener { anim ->
                val t = anim.animatedValue as Float
                outer.scaleX = 0.94f + t * 0.14f
                outer.scaleY = 0.94f + t * 0.14f
                outer.alpha = 0.85f - t * 0.55f
                inner.scaleX = 0.97f + t * 0.06f
                inner.scaleY = 0.97f + t * 0.06f
                inner.alpha = 0.95f - t * 0.35f
            }
            start()
        }
    }

    private fun dispatchServiceAction(action: String) {
        val intent = Intent(this, VoidCallService::class.java).apply {
            this.action = action
            putExtra(VoidCallService.EXTRA_CALL_JSON, currentCallJson)
            putExtra(VoidCallService.EXTRA_CALL_ID, currentCallId)
        }
        startService(intent)
    }

    private fun computeInitials(displayName: String): String {
        val parts = displayName.trim().split(Regex("\\s+")).filter { it.isNotEmpty() }
        if (parts.isEmpty()) return "?"
        if (parts.size == 1) return parts[0].take(2).uppercase()
        return (parts.first().take(1) + parts.last().take(1)).uppercase()
    }

    private fun spacer(weight: Float): View =
        View(this).apply {
            layoutParams = LinearLayout.LayoutParams(1, 0, weight)
        }

    private fun dp(value: Int): Int =
        TypedValue.applyDimension(
            TypedValue.COMPLEX_UNIT_DIP,
            value.toFloat(),
            resources.displayMetrics,
        ).toInt()
}

private enum class CallGlyphType { PHONE, HANG_UP, VIDEO }

/**
 * Resolution-independent monochrome vector glyphs for [IncomingCallActivity].
 */
private class CallGlyphDrawable(
    private val type: CallGlyphType,
    private val color: Int,
) : Drawable() {
    private val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        this.color = this@CallGlyphDrawable.color
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
    }

    override fun draw(canvas: Canvas) {
        val b = bounds
        val w = b.width().toFloat()
        val h = b.height().toFloat()
        if (w <= 0 || h <= 0) return

        paint.strokeWidth = w * 0.085f
        when (type) {
            CallGlyphType.PHONE -> {
                val p = Path().apply {
                    moveTo(b.left + w * 0.24f, b.top + h * 0.22f)
                    lineTo(b.left + w * 0.36f, b.top + h * 0.22f)
                    lineTo(b.left + w * 0.43f, b.top + h * 0.38f)
                    lineTo(b.left + w * 0.34f, b.top + h * 0.45f)
                    quadTo(
                        b.left + w * 0.44f,
                        b.top + h * 0.62f,
                        b.left + w * 0.56f,
                        b.top + h * 0.67f,
                    )
                    lineTo(b.left + w * 0.63f, b.top + h * 0.58f)
                    lineTo(b.left + w * 0.78f, b.top + h * 0.65f)
                    lineTo(b.left + w * 0.78f, b.top + h * 0.78f)
                    quadTo(
                        b.left + w * 0.52f,
                        b.top + h * 0.86f,
                        b.left + w * 0.31f,
                        b.top + h * 0.65f,
                    )
                    quadTo(
                        b.left + w * 0.14f,
                        b.top + h * 0.46f,
                        b.left + w * 0.24f,
                        b.top + h * 0.22f,
                    )
                }
                canvas.drawPath(p, paint)
            }

            CallGlyphType.HANG_UP -> {
                canvas.save()
                val arc = RectF(
                    b.left + w * 0.12f,
                    b.top + h * 0.42f,
                    b.left + w * 0.88f,
                    b.top + h * 0.92f,
                )
                canvas.drawArc(arc, 200f, 140f, false, paint)
                paint.style = Paint.Style.FILL
                canvas.drawCircle(b.left + w * 0.20f, b.top + h * 0.63f, w * 0.08f, paint)
                canvas.drawCircle(b.left + w * 0.80f, b.top + h * 0.63f, w * 0.08f, paint)
                paint.style = Paint.Style.STROKE
                canvas.restore()
            }

            CallGlyphType.VIDEO -> {
                val body = RectF(
                    b.left + w * 0.12f,
                    b.top + h * 0.28f,
                    b.left + w * 0.65f,
                    b.top + h * 0.72f,
                )
                canvas.drawRoundRect(body, w * 0.10f, w * 0.10f, paint)
                val lens = Path().apply {
                    moveTo(b.left + w * 0.68f, b.top + h * 0.42f)
                    lineTo(b.left + w * 0.88f, b.top + h * 0.30f)
                    lineTo(b.left + w * 0.88f, b.top + h * 0.70f)
                    lineTo(b.left + w * 0.68f, b.top + h * 0.58f)
                    close()
                }
                canvas.drawPath(lens, paint)
            }
        }
    }

    override fun setAlpha(alpha: Int) {
        paint.alpha = alpha
    }

    override fun setColorFilter(colorFilter: ColorFilter?) {
        paint.colorFilter = colorFilter
    }

    @Deprecated("Deprecated in Java")
    override fun getOpacity(): Int = PixelFormat.TRANSLUCENT
}
