package com.example.voidchat

import android.content.Context
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.Typeface
import android.graphics.drawable.GradientDrawable
import android.os.Handler
import android.os.Looper
import android.text.TextUtils
import android.util.TypedValue
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.widget.LinearLayout
import android.widget.TextView
import kotlin.math.atan2
import kotlin.math.cos
import kotlin.math.roundToInt
import kotlin.math.sin

/**
 * Window A: Full-screen touch-transparent TYPE_ACCESSIBILITY_OVERLAY canvas.
 * Never steals focus, never dismisses the IME, and renders:
 * - Subtle 1.5dp neutral #E5E5E5 hairline edge frame while driving
 * - Open Skydive `ink.draw` annotations + crisp monochrome tap ripples
 */
class SkydiveDrawCanvasView(context: Context) : View(context) {
    data class DrawMark(
        val id: String,
        val shape: String,
        val x: Float,
        val y: Float,
        val w: Float,
        val h: Float,
        val x2: Float,
        val y2: Float,
        val r: Float,
        val label: String?,
        val step: Int?,
        val color: Int,
        val strokeWidthPx: Float,
        val expiresAtMs: Long?,
    )

    private val marks = mutableListOf<DrawMark>()
    private var drivingFrameActive = false
    private val mainHandler = Handler(Looper.getMainLooper())
    private val sweepRunnable = Runnable { pruneExpired() }

    private val framePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        color = Color.parseColor("#E5E5E5")
    }
    private val strokePaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.STROKE
        strokeCap = Paint.Cap.ROUND
        strokeJoin = Paint.Join.ROUND
    }
    private val fillPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        style = Paint.Style.FILL
    }
    private val textPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
        color = Color.parseColor("#F5F5F5")
        typeface = Typeface.create(Typeface.SANS_SERIF, Typeface.BOLD)
    }

    init {
        visibility = View.GONE
    }

    private fun dp(v: Float): Float =
        TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v, resources.displayMetrics)

    fun syncVisibility() {
        val next = if (drivingFrameActive || marks.isNotEmpty()) View.VISIBLE else View.GONE
        if (visibility != next) {
            visibility = next
        }
    }

    fun setDrivingFrameActive(active: Boolean) {
        if (drivingFrameActive == active) return
        drivingFrameActive = active
        syncVisibility()
        invalidate()
    }

    fun upsertMark(mark: DrawMark) {
        marks.removeAll { it.id == mark.id }
        marks.add(mark)
        while (marks.size > 24) {
            marks.removeAt(0)
        }
        syncVisibility()
        invalidate()
        scheduleSweep()
    }

    fun showTapRipple(physX: Float, physY: Float) {
        val id = "tap_${System.nanoTime()}"
        upsertMark(
            DrawMark(
                id = id,
                shape = "ripple",
                x = physX,
                y = physY,
                w = 0f,
                h = 0f,
                x2 = 0f,
                y2 = 0f,
                r = dp(20f),
                label = null,
                step = null,
                color = Color.parseColor("#E5E5E5"),
                strokeWidthPx = dp(1.5f),
                expiresAtMs = System.currentTimeMillis() + 600L,
            ),
        )
    }

    fun eraseById(id: String) {
        marks.removeAll { it.id == id }
        syncVisibility()
        invalidate()
    }

    fun clearAll() {
        marks.clear()
        mainHandler.removeCallbacks(sweepRunnable)
        syncVisibility()
        invalidate()
    }

    private fun scheduleSweep() {
        mainHandler.removeCallbacks(sweepRunnable)
        val now = System.currentTimeMillis()
        val next = marks.mapNotNull { it.expiresAtMs }.minOrNull() ?: return
        val delay = (next - now).coerceAtLeast(60L)
        mainHandler.postDelayed(sweepRunnable, delay)
    }

    private fun pruneExpired() {
        val now = System.currentTimeMillis()
        val changed = marks.removeAll { it.expiresAtMs != null && it.expiresAtMs <= now }
        if (changed) {
            syncVisibility()
            invalidate()
        }
        scheduleSweep()
    }

    override fun onDraw(canvas: Canvas) {
        super.onDraw(canvas)
        if (!drivingFrameActive && marks.isEmpty()) return

        if (drivingFrameActive && width > 0 && height > 0) {
            val strokePx = dp(1.5f).coerceAtLeast(1.5f)
            val inset = strokePx / 2f
            framePaint.strokeWidth = strokePx
            canvas.drawRect(inset, inset, width - inset, height - inset, framePaint)
        }

        if (marks.isEmpty()) return
        val now = System.currentTimeMillis()

        for (m in marks) {
            if (m.expiresAtMs != null && m.expiresAtMs <= now) continue
            strokePaint.color = m.color
            strokePaint.strokeWidth = m.strokeWidthPx.coerceAtLeast(dp(1.5f))
            strokePaint.pathEffect = null

            when (m.shape) {
                "ripple" -> {
                    fillPaint.color = Color.argb(30, 245, 245, 245)
                    canvas.drawCircle(m.x, m.y, m.r, fillPaint)
                    canvas.drawCircle(m.x, m.y, m.r, strokePaint)
                    fillPaint.color = Color.parseColor("#F5F5F5")
                    canvas.drawCircle(m.x, m.y, dp(3f), fillPaint)
                }

                "rect", "box", "highlight" -> {
                    val rect = RectF(m.x, m.y, m.x + m.w, m.y + m.h)
                    val radius = dp(8f)
                    fillPaint.color = Color.argb(
                        24,
                        Color.red(m.color),
                        Color.green(m.color),
                        Color.blue(m.color),
                    )
                    canvas.drawRoundRect(rect, radius, radius, fillPaint)
                    canvas.drawRoundRect(rect, radius, radius, strokePaint)
                    if (!m.label.isNullOrBlank()) {
                        drawPillLabel(canvas, m.x, (m.y - dp(26f)).coerceAtLeast(dp(28f)), m.label, m.color)
                    }
                }

                "circle" -> {
                    val r = m.r.coerceAtLeast(dp(18f))
                    fillPaint.color = Color.argb(
                        24,
                        Color.red(m.color),
                        Color.green(m.color),
                        Color.blue(m.color),
                    )
                    canvas.drawCircle(m.x, m.y, r, fillPaint)
                    canvas.drawCircle(m.x, m.y, r, strokePaint)
                    if (!m.label.isNullOrBlank()) {
                        drawPillLabel(canvas, m.x - r, (m.y - r - dp(28f)).coerceAtLeast(dp(28f)), m.label, m.color)
                    }
                }

                "ellipse" -> {
                    val rect = RectF(m.x, m.y, m.x + m.w, m.y + m.h)
                    canvas.drawOval(rect, strokePaint)
                }

                "line" -> {
                    canvas.drawLine(m.x, m.y, m.x2, m.y2, strokePaint)
                }

                "arrow" -> {
                    canvas.drawLine(m.x, m.y, m.x2, m.y2, strokePaint)
                    drawArrowHead(canvas, m.x, m.y, m.x2, m.y2, m.color)
                    if (!m.label.isNullOrBlank()) {
                        drawPillLabel(canvas, (m.x + m.x2) / 2f, (m.y + m.y2) / 2f - dp(24f), m.label, m.color)
                    }
                }

                "step" -> {
                    val badgeR = dp(13f)
                    fillPaint.color = Color.parseColor("#0A0A0A")
                    canvas.drawCircle(m.x, m.y, badgeR, fillPaint)
                    canvas.drawCircle(m.x, m.y, badgeR, strokePaint)
                    textPaint.textSize = dp(11.5f)
                    textPaint.textAlign = Paint.Align.CENTER
                    val num = (m.step ?: 1).toString()
                    val baseline = m.y - (textPaint.descent() + textPaint.ascent()) / 2f
                    canvas.drawText(num, m.x, baseline, textPaint)
                    if (!m.label.isNullOrBlank()) {
                        drawPillLabel(canvas, m.x + badgeR + dp(6f), m.y - dp(12f), m.label, m.color)
                    }
                }

                "label", "text", "card", "answer" -> {
                    val text = m.label?.takeIf { it.isNotBlank() } ?: continue
                    drawCardLabel(canvas, m.x, m.y, text, m.color)
                }
            }
        }
    }

    private fun drawArrowHead(
        canvas: Canvas,
        x1: Float,
        y1: Float,
        x2: Float,
        y2: Float,
        color: Int,
    ) {
        val angle = atan2((y2 - y1).toDouble(), (x2 - x1).toDouble())
        val len = dp(12f)
        val spread = Math.toRadians(28.0)
        val path = Path().apply {
            moveTo(x2, y2)
            lineTo(
                (x2 - len * cos(angle - spread)).toFloat(),
                (y2 - len * sin(angle - spread)).toFloat(),
            )
            moveTo(x2, y2)
            lineTo(
                (x2 - len * cos(angle + spread)).toFloat(),
                (y2 - len * sin(angle + spread)).toFloat(),
            )
        }
        strokePaint.color = color
        canvas.drawPath(path, strokePaint)
    }

    private fun drawPillLabel(canvas: Canvas, x: Float, y: Float, text: String, accent: Int) {
        textPaint.textSize = dp(11.5f)
        textPaint.textAlign = Paint.Align.LEFT
        val fm = textPaint.fontMetrics
        val textH = fm.descent - fm.ascent
        val padH = dp(8f)
        val padV = dp(4.5f)
        val tw = textPaint.measureText(text)
        val pillW = tw + padH * 2
        val pillH = textH + padV * 2
        val left = x.coerceIn(dp(8f), (width - pillW - dp(8f)).coerceAtLeast(dp(8f)))
        val top = y.coerceIn(dp(24f), (height - pillH - dp(12f)).coerceAtLeast(dp(24f)))
        val rect = RectF(left, top, left + pillW, top + pillH)

        fillPaint.color = Color.parseColor("#0A0A0A")
        canvas.drawRoundRect(rect, dp(999f), dp(999f), fillPaint)
        strokePaint.color = accent
        strokePaint.strokeWidth = dp(1f).coerceAtLeast(1f)
        canvas.drawRoundRect(rect, dp(999f), dp(999f), strokePaint)
        canvas.drawText(text, rect.left + padH, rect.top + padV - fm.ascent, textPaint)
    }

    private fun drawCardLabel(canvas: Canvas, x: Float, y: Float, text: String, accent: Int) {
        textPaint.textSize = dp(12.5f)
        textPaint.textAlign = Paint.Align.LEFT
        val fm = textPaint.fontMetrics
        val lineH = (fm.descent - fm.ascent) * 1.25f
        val lines = text.split("\n").take(6)
        val pad = dp(10f)
        val maxW = lines.maxOfOrNull { textPaint.measureText(it) } ?: dp(80f)
        val cardW = (maxW + pad * 2).coerceAtMost(width - dp(24f))
        val cardH = lines.size * lineH + pad * 2
        val left = x.coerceIn(dp(12f), (width - cardW - dp(12f)).coerceAtLeast(dp(12f)))
        val top = y.coerceIn(dp(32f), (height - cardH - dp(32f)).coerceAtLeast(dp(32f)))
        val rect = RectF(left, top, left + cardW, top + cardH)

        fillPaint.color = Color.parseColor("#0A0A0A")
        canvas.drawRoundRect(rect, dp(10f), dp(10f), fillPaint)
        strokePaint.color = accent
        strokePaint.strokeWidth = dp(1f).coerceAtLeast(1f)
        canvas.drawRoundRect(rect, dp(10f), dp(10f), strokePaint)

        var baseline = top + pad - fm.ascent
        for (line in lines) {
            canvas.drawText(line, left + pad, baseline, textPaint)
            baseline += lineH
        }
    }
}

/**
 * Window B: Compact draggable OLED monochrome Floating Status Pill + inline
 * fail-closed Safety Confirmation card (`TYPE_ACCESSIBILITY_OVERLAY`).
 */
class SkydiveFloatingHudView(
    context: Context,
    private val onDragBy: (dx: Int, dy: Int) -> Unit,
    private val onTapOrb: () -> Unit,
    private val onStopPressed: () -> Unit,
    private val onConfirmReply: (confirmId: String, approved: Boolean) -> Unit,
) : LinearLayout(context) {

    private val dotView: View
    private val statusLabel: TextView
    private val detailLabel: TextView
    private val stopButton: TextView
    private val confirmContainer: LinearLayout
    private val confirmTitle: TextView
    private val confirmSummary: TextView
    private val denyButton: TextView
    private val approveButton: TextView

    private var activeConfirmId: String? = null
    private var downRawX = 0f
    private var downRawY = 0f
    private var moved = false

    private fun dp(v: Int): Int =
        TypedValue.applyDimension(TypedValue.COMPLEX_UNIT_DIP, v.toFloat(), resources.displayMetrics)
            .roundToInt()

    private fun strokePx(v: Int): Int = dp(v).coerceAtLeast(1)

    init {
        orientation = VERTICAL
        gravity = Gravity.END

        // --- Compact monochrome OLED status pill ---
        val pill = LinearLayout(context).apply {
            orientation = HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(12), dp(7), dp(7), dp(7))
            background = GradientDrawable().apply {
                setColor(Color.parseColor("#0A0A0A"))
                cornerRadius = dp(999).toFloat()
                setStroke(strokePx(1), Color.parseColor("#262626"))
            }
        }

        dotView = View(context).apply {
            layoutParams = LayoutParams(dp(6), dp(6)).apply {
                marginEnd = dp(8)
            }
            background = GradientDrawable().apply {
                shape = GradientDrawable.OVAL
                setColor(Color.parseColor("#F5F5F5"))
            }
        }
        pill.addView(dotView)

        val textCol = LinearLayout(context).apply {
            orientation = VERTICAL
            layoutParams = LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT).apply {
                marginEnd = dp(10)
            }
        }
        statusLabel = TextView(context).apply {
            text = "Skydive"
            setTextColor(Color.parseColor("#F5F5F5"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 11.5f)
            typeface = Typeface.create(Typeface.SANS_SERIF, Typeface.BOLD)
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        detailLabel = TextView(context).apply {
            text = "Ready"
            setTextColor(Color.parseColor("#8E8E93"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 10f)
            maxLines = 1
            maxWidth = dp(148)
            ellipsize = TextUtils.TruncateAt.END
        }
        textCol.addView(statusLabel)
        textCol.addView(detailLabel)
        pill.addView(textCol)

        stopButton = TextView(context).apply {
            text = "STOP"
            setTextColor(Color.parseColor("#EF4444"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 10.5f)
            typeface = Typeface.create(Typeface.SANS_SERIF, Typeface.BOLD)
            letterSpacing = 0.04f
            setPadding(dp(10), dp(6), dp(10), dp(6))
            background = GradientDrawable().apply {
                setColor(Color.parseColor("#141414"))
                cornerRadius = dp(999).toFloat()
                setStroke(strokePx(1), Color.parseColor("#262626"))
            }
            setOnClickListener { onStopPressed() }
        }
        pill.addView(stopButton)

        pill.setOnTouchListener { _, ev ->
            when (ev.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    downRawX = ev.rawX
                    downRawY = ev.rawY
                    moved = false
                    true
                }

                MotionEvent.ACTION_MOVE -> {
                    val dx = (ev.rawX - downRawX).toInt()
                    val dy = (ev.rawY - downRawY).toInt()
                    if (kotlin.math.abs(dx) > 4 || kotlin.math.abs(dy) > 4) {
                        moved = true
                        downRawX = ev.rawX
                        downRawY = ev.rawY
                        onDragBy(dx, dy)
                    }
                    true
                }

                MotionEvent.ACTION_UP -> {
                    if (!moved) {
                        onTapOrb()
                    }
                    true
                }

                else -> false
            }
        }

        addView(pill)

        // --- Inline Safety Confirmation card (hidden until confirm.request) ---
        confirmContainer = LinearLayout(context).apply {
            orientation = VERTICAL
            visibility = View.GONE
            setPadding(dp(14), dp(12), dp(14), dp(12))
            layoutParams = LayoutParams(dp(276), LayoutParams.WRAP_CONTENT).apply {
                topMargin = dp(8)
            }
            background = GradientDrawable().apply {
                setColor(Color.parseColor("#0A0A0A"))
                cornerRadius = dp(12).toFloat()
                setStroke(strokePx(1), Color.parseColor("#262626"))
            }
        }

        confirmTitle = TextView(context).apply {
            text = "CONFIRM ACTION"
            setTextColor(Color.parseColor("#EF4444"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 10f)
            typeface = Typeface.create(Typeface.SANS_SERIF, Typeface.BOLD)
            letterSpacing = 0.08f
        }
        confirmSummary = TextView(context).apply {
            setTextColor(Color.parseColor("#F5F5F5"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f)
            layoutParams = LayoutParams(LayoutParams.MATCH_PARENT, LayoutParams.WRAP_CONTENT).apply {
                topMargin = dp(4)
                bottomMargin = dp(10)
            }
        }
        val btnRow = LinearLayout(context).apply {
            orientation = HORIZONTAL
            gravity = Gravity.END
        }
        denyButton = TextView(context).apply {
            text = "Deny"
            setTextColor(Color.parseColor("#EF4444"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
            typeface = Typeface.create(Typeface.SANS_SERIF, Typeface.BOLD)
            setPadding(dp(14), dp(7), dp(14), dp(7))
            layoutParams = LayoutParams(LayoutParams.WRAP_CONTENT, LayoutParams.WRAP_CONTENT).apply {
                marginEnd = dp(8)
            }
            background = GradientDrawable().apply {
                setColor(Color.parseColor("#141414"))
                cornerRadius = dp(8).toFloat()
                setStroke(strokePx(1), Color.parseColor("#262626"))
            }
            setOnClickListener {
                val id = activeConfirmId ?: return@setOnClickListener
                hideConfirm()
                onConfirmReply(id, false)
            }
        }
        approveButton = TextView(context).apply {
            text = "Approve"
            setTextColor(Color.parseColor("#0A0A0A"))
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12f)
            typeface = Typeface.create(Typeface.SANS_SERIF, Typeface.BOLD)
            setPadding(dp(14), dp(7), dp(14), dp(7))
            background = GradientDrawable().apply {
                setColor(Color.parseColor("#F5F5F5"))
                cornerRadius = dp(8).toFloat()
            }
            setOnClickListener {
                val id = activeConfirmId ?: return@setOnClickListener
                hideConfirm()
                onConfirmReply(id, true)
            }
        }
        btnRow.addView(denyButton)
        btnRow.addView(approveButton)

        confirmContainer.addView(confirmTitle)
        confirmContainer.addView(confirmSummary)
        confirmContainer.addView(btnRow)
        addView(confirmContainer)
    }

    fun updateStatus(status: String, detail: String, active: Boolean) {
        statusLabel.text = status.ifBlank { "Skydive" }
        detailLabel.text = detail.ifBlank { if (active) "Running" else "Ready" }
        (dotView.background as? GradientDrawable)?.setColor(
            Color.parseColor(if (active) "#F5F5F5" else "#555555"),
        )
    }

    fun showConfirm(confirmId: String, summary: String) {
        activeConfirmId = confirmId
        confirmSummary.text = summary
        confirmContainer.visibility = View.VISIBLE
    }

    fun hideConfirm() {
        activeConfirmId = null
        confirmContainer.visibility = View.GONE
    }
}
