package com.example.voidchat

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.AccessibilityServiceInfo
import android.accessibilityservice.GestureDescription
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.PixelFormat
import android.graphics.Rect
import android.graphics.RectF
import android.graphics.Typeface
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.DisplayMetrics
import android.view.Choreographer
import android.view.Display
import android.view.Gravity
import android.view.KeyEvent
import android.view.View
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import android.view.accessibility.AccessibilityWindowInfo
import java.io.ByteArrayOutputStream
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt

/**
 * Native system-wide Android Accessibility engine for VoidChat Skydive.
 *
 * Capabilities:
 * - Two-window `TYPE_ACCESSIBILITY_OVERLAY`:
 *     Window A: touch-transparent full-screen draw/ink canvas (never steals IME focus)
 *     Window B: compact draggable monochrome Orb/Pill HUD + inline fail-closed Confirm card
 * - API 30+ `takeScreenshot()` with 2-vsync hide/restore + 200ms watchdog, >=1050ms rate limit,
 *   guaranteed `hardwareBuffer.close()`, `isPassword` pixel blackout, optional Set-of-Mark `#N`
 *   badges on background executor, and `FLAG_SECURE` AX-only fallback.
 * - Full human phone interaction: tap, double-tap, long-press, drag, scroll, type, Back/Home/
 *   Recents/Notifications/QuickSettings, and fuzzy `PackageManager` app launch.
 * - Dynamic `FLAG_REQUEST_FILTER_KEY_EVENTS` toggled ONLY while `isDriving == true` for the
 *   hardware Volume-Down emergency kill switch.
 */
class VoidSkydiveAccessibilityService : AccessibilityService() {

    companion object {
        @Volatile
        var instance: VoidSkydiveAccessibilityService? = null
            private set

        @Volatile
        var eventSinkCallback: ((Map<String, Any?>) -> Unit)? = null

        private const val MIN_SCREENSHOT_INTERVAL_MS_LEGACY = 1050L
        private const val MIN_SCREENSHOT_INTERVAL_MS_MODERN = 700L
        private const val MAX_AX_ELEMENTS = 120
    }

    data class IndexedElement(
        val n: Int,
        val role: String,
        val title: String,
        val label: String,
        val placeholder: String,
        val viewId: String,
        val value: String,
        val className: String,
        val clickable: Boolean,
        val editable: Boolean,
        val enabled: Boolean,
        val bounds: Rect,
        val node: AccessibilityNodeInfo?,
    )

    private val mainHandler = Handler(Looper.getMainLooper())
    private val workerExecutor = Executors.newSingleThreadExecutor { r ->
        Thread(r, "VoidSkydiveCapture").apply { isDaemon = true }
    }

    private var windowManager: WindowManager? = null
    private var drawCanvasView: SkydiveDrawCanvasView? = null
    private var hudView: SkydiveFloatingHudView? = null
    private var hudParams: WindowManager.LayoutParams? = null
    private var hudVisible = false

    @Volatile
    private var isDriving = false

    @Volatile
    private var lastFrontmostPackage: String? = null

    @Volatile
    private var lastScreenshotAtMs: Long = 0L

    private var lastElements: List<IndexedElement> = emptyList()
    private var lastFrameW: Int = 1080
    private var lastFrameH: Int = 2400

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
        windowManager = getSystemService(WINDOW_SERVICE) as WindowManager
        setDrivingMode(false)
        emitEvent(
            mapOf(
                "event" to "service_state",
                "connected" to true,
            ),
        )
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        if (event == null) return
        val pkg = event.packageName?.toString()
        if (pkg.isNullOrBlank()) return
        val lower = pkg.lowercase()
        if (lower == "com.android.systemui" ||
            lower.contains("inputmethod") ||
            lower.contains("honeyboard") ||
            lower.contains("swiftkey") ||
            lower == "android"
        ) {
            return
        }
        lastFrontmostPackage = pkg
    }

    override fun onInterrupt() {
        triggerEmergencyStop("system_interrupt")
    }

    override fun onDestroy() {
        removeOverlays()
        recycleElements(lastElements)
        lastElements = emptyList()
        workerExecutor.shutdownNow()
        instance = null
        emitEvent(
            mapOf(
                "event" to "service_state",
                "connected" to false,
            ),
        )
        super.onDestroy()
    }

    override fun onKeyEvent(event: KeyEvent?): Boolean {
        if (!isDriving || event == null) return false
        if (event.keyCode == KeyEvent.KEYCODE_VOLUME_DOWN && event.action == KeyEvent.ACTION_DOWN) {
            triggerEmergencyStop("volume_down")
            return true
        }
        return false
    }

    fun setDrivingMode(driving: Boolean) {
        isDriving = driving
        mainHandler.post {
            if (driving) {
                ensureOverlaysAttached()
            }
            drawCanvasView?.setDrivingFrameActive(driving)
            try {
                val info = serviceInfo ?: return@post
                info.flags = if (driving) {
                    info.flags or AccessibilityServiceInfo.FLAG_REQUEST_FILTER_KEY_EVENTS
                } else {
                    info.flags and AccessibilityServiceInfo.FLAG_REQUEST_FILTER_KEY_EVENTS.inv()
                }
                serviceInfo = info
            } catch (_: Exception) {
            }
        }
    }

    fun triggerEmergencyStop(source: String) {
        setDrivingMode(false)
        mainHandler.post {
            drawCanvasView?.setDrivingFrameActive(false)
            drawCanvasView?.clearAll()
            hudView?.hideConfirm()
            hudView?.updateStatus("Stopped", "Halted ($source)", false)
        }
        emitEvent(
            mapOf(
                "event" to "emergency_stop",
                "scope" to "escape",
                "source" to source,
            ),
        )
    }

    // --- Two-window TYPE_ACCESSIBILITY_OVERLAY management ---

    fun showHud(status: String, detail: String, active: Boolean) {
        mainHandler.post {
            ensureOverlaysAttached()
            hudVisible = true
            hudView?.visibility = View.VISIBLE
            hudView?.updateStatus(status, detail, active)
        }
    }

    fun hideHud() {
        mainHandler.post {
            hudVisible = false
            hudView?.hideConfirm()
            hudView?.visibility = View.GONE
        }
    }

    fun showConfirmOverlay(confirmId: String, summary: String) {
        mainHandler.post {
            ensureOverlaysAttached()
            hudVisible = true
            hudView?.visibility = View.VISIBLE
            hudView?.updateStatus("Waiting for you", "Approval required", true)
            hudView?.showConfirm(confirmId, summary)
        }
    }

    fun hideConfirmOverlay() {
        mainHandler.post {
            hudView?.hideConfirm()
        }
    }

    fun drawOverlayMark(args: Map<String, Any?>) {
        mainHandler.post {
            ensureOverlaysAttached()
            val shape = (args["shape"] as? String)?.lowercase() ?: return@post
            if (shape == "clear") {
                drawCanvasView?.clearAll()
                return@post
            }
            if (shape == "erase") {
                val id = args["id"] as? String
                if (!id.isNullOrBlank()) {
                    drawCanvasView?.eraseById(id)
                }
                return@post
            }

            val (physW, physH) = getPhysicalScreenSize()
            val fw = (args["frameWidth"] as? Number)?.toFloat()?.takeIf { it > 0f }
                ?: lastFrameW.toFloat().coerceAtLeast(1f)
            val fh = (args["frameHeight"] as? Number)?.toFloat()?.takeIf { it > 0f }
                ?: lastFrameH.toFloat().coerceAtLeast(1f)
            val sx = physW.toFloat() / fw
            val sy = physH.toFloat() / fh

            val id = (args["id"] as? String)?.takeIf { it.isNotBlank() }
                ?: "mark_${System.nanoTime()}"
            val x = ((args["x"] as? Number)?.toFloat() ?: 0f) * sx
            val y = ((args["y"] as? Number)?.toFloat() ?: 0f) * sy
            val w = ((args["w"] as? Number)?.toFloat() ?: 0f) * sx
            val h = ((args["h"] as? Number)?.toFloat() ?: 0f) * sy
            val x2 = ((args["x2"] as? Number)?.toFloat() ?: 0f) * sx
            val y2 = ((args["y2"] as? Number)?.toFloat() ?: 0f) * sy
            val r = ((args["r"] as? Number)?.toFloat() ?: 28f) * min(sx, sy)
            val label = args["label"] as? String
            val step = (args["step"] as? Number)?.toInt()
            val colorInt = parseColor(args["color"] as? String)
            val widthDp = ((args["width"] as? Number)?.toFloat() ?: 2.5f).coerceIn(1f, 16f)
            val widthPx = widthDp * resources.displayMetrics.density
            val keep = args["keep"] as? Boolean ?: false
            val ttlMs = (args["ttlMs"] as? Number)?.toLong() ?: if (keep) 0L else 6000L
            val expiresAt = if (keep || ttlMs <= 0L) null else System.currentTimeMillis() + ttlMs

            drawCanvasView?.upsertMark(
                SkydiveDrawCanvasView.DrawMark(
                    id = id,
                    shape = shape,
                    x = x,
                    y = y,
                    w = w,
                    h = h,
                    x2 = x2,
                    y2 = y2,
                    r = r,
                    label = label,
                    step = step,
                    color = colorInt,
                    strokeWidthPx = widthPx,
                    expiresAtMs = expiresAt,
                ),
            )
        }
    }

    fun clearDrawings() {
        mainHandler.post {
            drawCanvasView?.clearAll()
        }
    }

    private fun ensureOverlaysAttached() {
        val wm = windowManager ?: return
        if (drawCanvasView == null) {
            val canvasView = SkydiveDrawCanvasView(this).apply {
                syncVisibility()
            }
            val drawLp = WindowManager.LayoutParams(
                WindowManager.LayoutParams.MATCH_PARENT,
                WindowManager.LayoutParams.MATCH_PARENT,
                WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
                WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                    WindowManager.LayoutParams.FLAG_NOT_TOUCHABLE or
                    WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
                    WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
                PixelFormat.TRANSLUCENT,
            )
            try {
                wm.addView(canvasView, drawLp)
                drawCanvasView = canvasView
            } catch (_: Exception) {
            }
        }

        if (hudView == null) {
            val density = resources.displayMetrics.density
            val lp = WindowManager.LayoutParams(
                WindowManager.LayoutParams.WRAP_CONTENT,
                WindowManager.LayoutParams.WRAP_CONTENT,
                WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
                WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                    WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL,
                PixelFormat.TRANSLUCENT,
            ).apply {
                gravity = Gravity.TOP or Gravity.END
                x = (12 * density).roundToInt()
                y = (72 * density).roundToInt()
            }

            val view = SkydiveFloatingHudView(
                context = this,
                onDragBy = { dx, dy ->
                    val current = hudParams ?: return@SkydiveFloatingHudView
                    current.x = (current.x - dx).coerceAtLeast(0)
                    current.y = (current.y + dy).coerceAtLeast(0)
                    try {
                        wm.updateViewLayout(hudView, current)
                    } catch (_: Exception) {
                    }
                },
                onTapOrb = {
                    val launch = Intent(this, MainActivity::class.java).apply {
                        flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP
                    }
                    try {
                        startActivity(launch)
                    } catch (_: Exception) {
                    }
                    emitEvent(mapOf("event" to "hud_tapped"))
                },
                onStopPressed = {
                    triggerEmergencyStop("hud_stop")
                },
                onConfirmReply = { confirmId, approved ->
                    emitEvent(
                        mapOf(
                            "event" to "confirm_reply",
                            "confirmId" to confirmId,
                            "approved" to approved,
                        ),
                    )
                },
            ).apply {
                visibility = if (hudVisible) View.VISIBLE else View.GONE
            }

            try {
                wm.addView(view, lp)
                hudView = view
                hudParams = lp
            } catch (_: Exception) {
            }
        }
    }

    private fun removeOverlays() {
        val wm = windowManager ?: return
        mainHandler.post {
            drawCanvasView?.let {
                try {
                    wm.removeView(it)
                } catch (_: Exception) {
                }
            }
            hudView?.let {
                try {
                    wm.removeView(it)
                } catch (_: Exception) {
                }
            }
            drawCanvasView = null
            hudView = null
            hudParams = null
        }
    }

    // --- Screen capture + AX tree + password blackout + optional SoM ---

    private fun getActiveAppRoot(): AccessibilityNodeInfo? {
        val direct = rootInActiveWindow
        if (direct != null) {
            val directPkg = direct.packageName?.toString()?.lowercase().orEmpty()
            if (directPkg.isNotEmpty() && directPkg != "com.android.systemui") {
                return direct
            }
        }
        val windowList = try {
            windows
        } catch (_: Exception) {
            null
        } ?: return direct

        var bestNode: AccessibilityNodeInfo? = null
        var bestLayer = Int.MIN_VALUE
        for (win in windowList) {
            try {
                if (win.type != AccessibilityWindowInfo.TYPE_APPLICATION) continue
                val candidate = win.root ?: continue
                val layer = win.layer
                if (win.isActive || bestNode == null || layer > bestLayer) {
                    if (bestNode != null && bestNode !== direct) {
                        bestNode.recycle()
                    }
                    bestNode = candidate
                    bestLayer = if (win.isActive) Int.MAX_VALUE else layer
                } else {
                    candidate.recycle()
                }
            } finally {
                try {
                    win.recycle()
                } catch (_: Exception) {
                }
            }
        }
        if (bestNode != null) {
            if (direct != null && direct !== bestNode) {
                direct.recycle()
            }
            return bestNode
        }
        return direct
    }

    private fun <T> withActiveRoot(block: (AccessibilityNodeInfo?) -> T): T {
        val root = getActiveAppRoot()
        return try {
            block(root)
        } finally {
            try {
                root?.recycle()
            } catch (_: Exception) {
            }
        }
    }

    fun getAxSnapshot(): Map<String, Any?> {
        val (physW, physH) = getPhysicalScreenSize()
        val (elements, _) = collectElementsAndPasswords()
        replaceLastElements(elements)
        val pkg = withActiveRoot { it?.packageName?.toString() } ?: lastFrontmostPackage
        return mapOf(
            "physWidth" to physW,
            "physHeight" to physH,
            "frameWidth" to lastFrameW,
            "frameHeight" to lastFrameH,
            "frontmostPackage" to pkg,
            "frontmostApp" to resolveAppLabel(pkg),
            "elements" to serializeElements(elements, physW, physH, lastFrameW, lastFrameH),
        )
    }

    fun captureScreen(
        includeSomBadges: Boolean,
        maxLongEdge: Int,
        jpegQuality: Int,
        callback: (Map<String, Any?>) -> Unit,
    ) {
        mainHandler.post {
            val (physW, physH) = getPhysicalScreenSize()
            val (elements, passwordRects) = collectElementsAndPasswords()
            replaceLastElements(elements)
            val pkg = withActiveRoot { it?.packageName?.toString() } ?: lastFrontmostPackage
            val appLabel = resolveAppLabel(pkg)

            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
                callback(
                    mapOf(
                        "ok" to false,
                        "secureBlocked" to true,
                        "error" to "takeScreenshot requires Android 11+ (API 30)",
                        "physWidth" to physW,
                        "physHeight" to physH,
                        "frontmostPackage" to pkg,
                        "frontmostApp" to appLabel,
                        "elements" to serializeElements(elements, physW, physH, physW, physH),
                    ),
                )
                return@post
            }

            val minIntervalMs = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                MIN_SCREENSHOT_INTERVAL_MS_MODERN
            } else {
                MIN_SCREENSHOT_INTERVAL_MS_LEGACY
            }
            val now = SystemClock.elapsedRealtime()
            val waitMs = minIntervalMs - (now - lastScreenshotAtMs)
            val runCapture = {
                captureAfterTwoVsyncs(
                    physW = physW,
                    physH = physH,
                    elements = elements,
                    passwordRects = passwordRects,
                    pkg = pkg,
                    appLabel = appLabel,
                    includeSomBadges = includeSomBadges,
                    maxLongEdge = maxLongEdge.coerceIn(480, 1440),
                    jpegQuality = jpegQuality.coerceIn(40, 92),
                    callback = callback,
                )
            }

            if (waitMs > 0L) {
                mainHandler.postDelayed(runCapture, waitMs)
            } else {
                runCapture()
            }
        }
    }

    private fun captureAfterTwoVsyncs(
        physW: Int,
        physH: Int,
        elements: List<IndexedElement>,
        passwordRects: List<Rect>,
        pkg: String?,
        appLabel: String?,
        includeSomBadges: Boolean,
        maxLongEdge: Int,
        jpegQuality: Int,
        callback: (Map<String, Any?>) -> Unit,
    ) {
        drawCanvasView?.visibility = View.INVISIBLE
        hudView?.visibility = View.INVISIBLE

        val restored = AtomicBoolean(false)
        fun restoreVisibility() {
            if (restored.compareAndSet(false, true)) {
                mainHandler.post {
                    drawCanvasView?.syncVisibility()
                    hudView?.visibility = if (hudVisible) View.VISIBLE else View.GONE
                }
            }
        }

        val triggered = AtomicBoolean(false)
        fun fireScreenshot() {
            if (!triggered.compareAndSet(false, true)) return
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
                restoreVisibility()
                return
            }
            lastScreenshotAtMs = SystemClock.elapsedRealtime()
            try {
                takeScreenshot(
                    Display.DEFAULT_DISPLAY,
                    workerExecutor,
                    object : TakeScreenshotCallback {
                        override fun onSuccess(screenshot: ScreenshotResult) {
                            restoreVisibility()
                            val hardwareBuffer = screenshot.hardwareBuffer
                            var hwBitmap: Bitmap? = null
                            var softBitmap: Bitmap? = null
                            var scaledBitmap: Bitmap? = null
                            try {
                                hwBitmap = Bitmap.wrapHardwareBuffer(
                                    hardwareBuffer,
                                    screenshot.colorSpace,
                                )
                                if (hwBitmap == null) {
                                    throw IllegalStateException("wrapHardwareBuffer returned null")
                                }
                                softBitmap = hwBitmap.copy(Bitmap.Config.ARGB_8888, true)
                                val srcW = softBitmap.width
                                val srcH = softBitmap.height

                                // 1) Pixel-level password field blackout (scaled to bitmap coords)
                                if (passwordRects.isNotEmpty() && physW > 0 && physH > 0) {
                                    val c = Canvas(softBitmap)
                                    val blackPaint = Paint().apply {
                                        color = Color.BLACK
                                        style = Paint.Style.FILL
                                    }
                                    val sx = srcW.toFloat() / physW.toFloat()
                                    val sy = srcH.toFloat() / physH.toFloat()
                                    for (r in passwordRects) {
                                        c.drawRect(
                                            r.left * sx,
                                            r.top * sy,
                                            r.right * sx,
                                            r.bottom * sy,
                                            blackPaint,
                                        )
                                    }
                                }

                                // 2) Downscale to maxLongEdge
                                val longEdge = max(srcW, srcH)
                                val scale = if (longEdge > maxLongEdge) {
                                    maxLongEdge.toFloat() / longEdge.toFloat()
                                } else {
                                    1f
                                }
                                val dstW = (srcW * scale).roundToInt().coerceAtLeast(1)
                                val dstH = (srcH * scale).roundToInt().coerceAtLeast(1)
                                scaledBitmap = if (scale < 0.999f) {
                                    Bitmap.createScaledBitmap(softBitmap, dstW, dstH, true)
                                } else {
                                    softBitmap
                                }
                                lastFrameW = dstW
                                lastFrameH = dstH

                                // 3) Optional Set-of-Mark `#N` badges for standalone BYOK VLM
                                if (includeSomBadges && elements.isNotEmpty() && physW > 0 && physH > 0) {
                                    drawSomBadges(scaledBitmap, elements, physW, physH, dstW, dstH)
                                }

                                // 4) Encode JPEG on background executor
                                val out = ByteArrayOutputStream()
                                scaledBitmap.compress(Bitmap.CompressFormat.JPEG, jpegQuality, out)
                                val jpegBytes = out.toByteArray()
                                val serializedElements = serializeElements(
                                    elements,
                                    physW,
                                    physH,
                                    dstW,
                                    dstH,
                                )

                                mainHandler.post {
                                    callback(
                                        mapOf(
                                            "ok" to true,
                                            "secureBlocked" to false,
                                            "jpeg" to jpegBytes,
                                            "width" to dstW,
                                            "height" to dstH,
                                            "physWidth" to physW,
                                            "physHeight" to physH,
                                            "frontmostPackage" to pkg,
                                            "frontmostApp" to appLabel,
                                            "elements" to serializedElements,
                                        ),
                                    )
                                }
                            } catch (e: Exception) {
                                mainHandler.post {
                                    callback(
                                        mapOf(
                                            "ok" to false,
                                            "secureBlocked" to true,
                                            "error" to (e.message ?: "screenshot processing failed"),
                                            "physWidth" to physW,
                                            "physHeight" to physH,
                                            "frontmostPackage" to pkg,
                                            "frontmostApp" to appLabel,
                                            "elements" to serializeElements(
                                                elements,
                                                physW,
                                                physH,
                                                lastFrameW,
                                                lastFrameH,
                                            ),
                                        ),
                                    )
                                }
                            } finally {
                                if (scaledBitmap != null && scaledBitmap !== softBitmap) {
                                    scaledBitmap.recycle()
                                }
                                softBitmap?.recycle()
                                hwBitmap?.recycle()
                                try {
                                    hardwareBuffer.close()
                                } catch (_: Exception) {
                                }
                            }
                        }

                        override fun onFailure(errorCode: Int) {
                            restoreVisibility()
                            // Android API 34 defines ERROR_TAKE_SCREENSHOT_SECURE_WINDOW = 6.
                            val isSecure = errorCode == 6
                            val detail = when (errorCode) {
                                1 -> "internal screenshot error"
                                2 -> "accessibility access unavailable"
                                3 -> "screenshot interval too short"
                                4 -> "invalid display"
                                5 -> "invalid window"
                                6 -> "window marked FLAG_SECURE"
                                else -> "takeScreenshot failed (code $errorCode)"
                            }
                            mainHandler.post {
                                callback(
                                    mapOf(
                                        "ok" to false,
                                        "secureBlocked" to isSecure,
                                        "errorCode" to errorCode,
                                        "error" to detail,
                                        "physWidth" to physW,
                                        "physHeight" to physH,
                                        "frameWidth" to lastFrameW,
                                        "frameHeight" to lastFrameH,
                                        "frontmostPackage" to pkg,
                                        "frontmostApp" to appLabel,
                                        "elements" to serializeElements(
                                            elements,
                                            physW,
                                            physH,
                                            lastFrameW,
                                            lastFrameH,
                                        ),
                                    ),
                                )
                            }
                        }
                    },
                )
            } catch (e: Exception) {
                restoreVisibility()
                callback(
                    mapOf(
                        "ok" to false,
                        "secureBlocked" to true,
                        "error" to (e.message ?: "takeScreenshot threw"),
                        "physWidth" to physW,
                        "physHeight" to physH,
                        "frontmostPackage" to pkg,
                        "frontmostApp" to appLabel,
                        "elements" to serializeElements(
                            elements,
                            physW,
                            physH,
                            lastFrameW,
                            lastFrameH,
                        ),
                    ),
                )
            }
        }

        // Wait 2 vsync frames so SurfaceFlinger commits invisible overlays,
        // with a 200ms watchdog fallback for static screens.
        mainHandler.postDelayed({ fireScreenshot() }, 200L)
        try {
            Choreographer.getInstance().postFrameCallback {
                Choreographer.getInstance().postFrameCallback {
                    mainHandler.postDelayed({ fireScreenshot() }, 18L)
                }
            }
        } catch (_: Exception) {
            fireScreenshot()
        }
    }

    private fun drawSomBadges(
        bitmap: Bitmap,
        elements: List<IndexedElement>,
        physW: Int,
        physH: Int,
        dstW: Int,
        dstH: Int,
    ) {
        val canvas = Canvas(bitmap)
        val sx = dstW.toFloat() / physW.toFloat()
        val sy = dstH.toFloat() / physH.toFloat()
        val boxPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.STROKE
            color = Color.argb(190, 229, 229, 229)
            strokeWidth = 1.5f
        }
        val bgPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            style = Paint.Style.FILL
            color = Color.parseColor("#0A0A0A")
        }
        val textPaint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.parseColor("#F5F5F5")
            textSize = (min(dstW, dstH) * 0.022f).coerceIn(11f, 18f)
            typeface = Typeface.create(Typeface.MONOSPACE, Typeface.BOLD)
        }

        for (el in elements.take(60)) {
            val l = (el.bounds.left * sx).coerceIn(0f, dstW - 2f)
            val t = (el.bounds.top * sy).coerceIn(0f, dstH - 2f)
            val r = (el.bounds.right * sx).coerceIn(l + 2f, dstW.toFloat())
            val b = (el.bounds.bottom * sy).coerceIn(t + 2f, dstH.toFloat())
            canvas.drawRect(l, t, r, b, boxPaint)

            val tag = "#${el.n}"
            val tw = textPaint.measureText(tag)
            val th = textPaint.textSize
            val pad = 3f
            val pill = RectF(
                l,
                t,
                (l + tw + pad * 2).coerceAtMost(dstW.toFloat()),
                (t + th + pad * 2).coerceAtMost(dstH.toFloat()),
            )
            canvas.drawRoundRect(pill, 4f, 4f, bgPaint)
            canvas.drawText(tag, pill.left + pad, pill.bottom - pad - 1f, textPaint)
        }
    }

    private fun collectElementsAndPasswords(): Pair<List<IndexedElement>, List<Rect>> {
        val root = getActiveAppRoot() ?: return Pair(emptyList(), emptyList())
        val (physW, physH) = getPhysicalScreenSize()
        val out = mutableListOf<IndexedElement>()
        val passwordRects = mutableListOf<Rect>()
        val seenBounds = HashSet<String>()

        fun walk(node: AccessibilityNodeInfo?, depth: Int) {
            if (node == null || depth > 28 || out.size >= MAX_AX_ELEMENTS) return
            val bounds = Rect()
            node.getBoundsInScreen(bounds)

            // Strictly skip password fields AND their entire subtree, recording bounds for pixel blackout.
            if (node.isPassword) {
                if (!bounds.isEmpty) {
                    passwordRects.add(Rect(bounds))
                }
                return
            }

            if (node.isVisibleToUser && !bounds.isEmpty && bounds.width() >= 12 && bounds.height() >= 12) {
                val clamped = Rect(
                    bounds.left.coerceIn(0, physW),
                    bounds.top.coerceIn(0, physH),
                    bounds.right.coerceIn(0, physW),
                    bounds.bottom.coerceIn(0, physH),
                )
                val text = node.text?.toString()?.trim().orEmpty()
                val desc = node.contentDescription?.toString()?.trim().orEmpty()
                val hint = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    node.hintText?.toString()?.trim().orEmpty()
                } else {
                    ""
                }
                val viewId = node.viewIdResourceName?.substringAfterLast('/')?.trim().orEmpty()
                val cls = node.className?.toString().orEmpty()
                val interactive = node.isClickable || node.isEditable || node.isCheckable || node.isLongClickable
                val hasText = text.isNotEmpty() || desc.isNotEmpty() || hint.isNotEmpty()

                if ((interactive || hasText) && clamped.width() >= 12 && clamped.height() >= 12) {
                    val key = "${clamped.left},${clamped.top},${clamped.right},${clamped.bottom}:$text:$desc"
                    if (seenBounds.add(key)) {
                        val role = classifyRole(cls, node.isEditable, node.isCheckable, node.isClickable)
                        out.add(
                            IndexedElement(
                                n = out.size + 1,
                                role = role,
                                title = text.take(120),
                                label = desc.take(120),
                                placeholder = hint.take(120),
                                viewId = viewId.take(80),
                                value = if (node.isEditable) text.take(120) else "",
                                className = cls,
                                clickable = node.isClickable,
                                editable = node.isEditable,
                                enabled = node.isEnabled,
                                bounds = clamped,
                                node = AccessibilityNodeInfo.obtain(node),
                            ),
                        )
                    }
                }
            }

            val childCount = node.childCount
            for (i in 0 until childCount) {
                if (out.size >= MAX_AX_ELEMENTS) break
                val child = node.getChild(i) ?: continue
                try {
                    walk(child, depth + 1)
                } finally {
                    child.recycle()
                }
            }
        }

        try {
            walk(root, 0)
        } finally {
            root.recycle()
        }
        return Pair(out, passwordRects)
    }

    private fun serializeElements(
        elements: List<IndexedElement>,
        physW: Int,
        physH: Int,
        frameW: Int,
        frameH: Int,
    ): List<Map<String, Any?>> {
        val sx = if (physW > 0) frameW.toDouble() / physW.toDouble() else 1.0
        val sy = if (physH > 0) frameH.toDouble() / physH.toDouble() else 1.0
        return elements.map { el ->
            val m = mutableMapOf<String, Any?>(
                "n" to el.n,
                "role" to el.role,
                "enabled" to el.enabled,
                "x" to (el.bounds.left * sx).roundToInt(),
                "y" to (el.bounds.top * sy).roundToInt(),
                "w" to (el.bounds.width() * sx).roundToInt().coerceAtLeast(1),
                "h" to (el.bounds.height() * sy).roundToInt().coerceAtLeast(1),
            )
            if (el.title.isNotEmpty()) m["title"] = el.title
            if (el.label.isNotEmpty()) m["label"] = el.label
            if (el.placeholder.isNotEmpty()) m["placeholder"] = el.placeholder
            if (el.viewId.isNotEmpty()) m["id"] = el.viewId
            if (el.value.isNotEmpty()) m["value"] = el.value
            m
        }
    }

    private fun replaceLastElements(next: List<IndexedElement>) {
        val old = lastElements
        lastElements = next
        recycleElements(old)
    }

    private fun recycleElements(items: List<IndexedElement>) {
        for (item in items) {
            try {
                item.node?.recycle()
            } catch (_: Exception) {
            }
        }
    }

    // --- System-wide Human Action Executor ---

    fun executeAction(args: Map<String, Any?>, callback: (Map<String, Any?>) -> Unit) {
        mainHandler.post {
            val action = (args["action"] as? String)?.lowercase().orEmpty()
            val (physW, physH) = getPhysicalScreenSize()
            val fw = (args["frameWidth"] as? Number)?.toFloat()?.takeIf { it > 0f }
                ?: lastFrameW.toFloat().coerceAtLeast(1f)
            val fh = (args["frameHeight"] as? Number)?.toFloat()?.takeIf { it > 0f }
                ?: lastFrameH.toFloat().coerceAtLeast(1f)
            val sx = physW.toFloat() / fw
            val sy = physH.toFloat() / fh

            fun mapPoint(x: Float, y: Float): Pair<Float, Float> {
                val px = (x * sx).coerceIn(2f, (physW - 2).toFloat().coerceAtLeast(2f))
                val py = (y * sy).coerceIn(2f, (physH - 2).toFloat().coerceAtLeast(2f))
                return Pair(px, py)
            }

            when (action) {
                "click", "tap" -> {
                    val elemN = (args["element"] as? Number)?.toInt()
                    if (elemN != null) {
                        clickElement(elemN, callback)
                        return@post
                    }
                    val x = (args["x"] as? Number)?.toFloat()
                    val y = (args["y"] as? Number)?.toFloat()
                    if (x != null && y != null) {
                        val (px, py) = mapPoint(x, y)
                        dispatchTap(px, py, 50L) { ok ->
                            callback(mapOf("ok" to ok, "via" to "hid-events"))
                        }
                        return@post
                    }
                    val label = (args["text"] as? String)?.trim().orEmpty()
                    if (label.isNotEmpty()) {
                        clickElementByLabel(label, isLongClick = false, callback)
                        return@post
                    }
                    callback(mapOf("ok" to false, "error" to "bad_command", "detail" to "Missing click target"))
                }

                "double" -> {
                    val elemN = (args["element"] as? Number)?.toInt()
                    val target = if (elemN != null) {
                        val el = lastElements.firstOrNull { it.n == elemN }
                        el?.let { Pair(it.bounds.exactCenterX(), it.bounds.exactCenterY()) }
                    } else {
                        val x = (args["x"] as? Number)?.toFloat()
                        val y = (args["y"] as? Number)?.toFloat()
                        if (x != null && y != null) mapPoint(x, y) else null
                    }
                    if (target == null) {
                        callback(mapOf("ok" to false, "error" to "stale_target"))
                        return@post
                    }
                    dispatchTap(target.first, target.second, 40L) { firstOk ->
                        mainHandler.postDelayed({
                            dispatchTap(target.first, target.second, 40L) { secondOk ->
                                callback(mapOf("ok" to (firstOk && secondOk), "via" to "hid-events"))
                            }
                        }, 85L)
                    }
                }

                "long_press", "long_click" -> {
                    val elemN = (args["element"] as? Number)?.toInt()
                    if (elemN != null) {
                        longClickElement(elemN, callback)
                        return@post
                    }
                    val x = (args["x"] as? Number)?.toFloat()
                    val y = (args["y"] as? Number)?.toFloat()
                    if (x != null && y != null) {
                        val (px, py) = mapPoint(x, y)
                        dispatchTap(px, py, 650L) { ok ->
                            callback(mapOf("ok" to ok, "via" to "hid-events"))
                        }
                        return@post
                    }
                    val label = (args["text"] as? String)?.trim().orEmpty()
                    if (label.isNotEmpty()) {
                        clickElementByLabel(label, isLongClick = true, callback)
                        return@post
                    }
                    callback(mapOf("ok" to false, "error" to "bad_command", "detail" to "Missing long_click target"))
                }

                "drag", "swipe" -> {
                    val x1 = (args["x1"] as? Number)?.toFloat() ?: return@post callback(
                        mapOf("ok" to false, "error" to "bad_command"),
                    )
                    val y1 = (args["y1"] as? Number)?.toFloat() ?: return@post callback(
                        mapOf("ok" to false, "error" to "bad_command"),
                    )
                    val x2 = (args["x2"] as? Number)?.toFloat() ?: return@post callback(
                        mapOf("ok" to false, "error" to "bad_command"),
                    )
                    val y2 = (args["y2"] as? Number)?.toFloat() ?: return@post callback(
                        mapOf("ok" to false, "error" to "bad_command"),
                    )
                    val (px1, py1) = mapPoint(x1, y1)
                    val (px2, py2) = mapPoint(x2, y2)
                    val durationMs = ((args["durationMs"] as? Number)?.toLong() ?: 320L).coerceIn(120L, 1200L)
                    dispatchSwipe(px1, py1, px2, py2, durationMs) { ok ->
                        callback(mapOf("ok" to ok, "via" to "hid-events"))
                    }
                }

                "scroll" -> {
                    // Open Skydive scroll convention: positive dy = scroll down (finger drags UP).
                    val dx = (args["dx"] as? Number)?.toFloat() ?: 0f
                    val dy = (args["dy"] as? Number)?.toFloat() ?: 400f
                    val anchorX = (args["x"] as? Number)?.toFloat()
                    val anchorY = (args["y"] as? Number)?.toFloat()
                    val marginX = physW * 0.08f
                    val marginY = physH * 0.12f
                    val (cx, cy) = if (anchorX != null && anchorY != null) {
                        val (mx, my) = mapPoint(anchorX, anchorY)
                        Pair(
                            mx.coerceIn(marginX, physW - marginX),
                            my.coerceIn(marginY, physH - marginY),
                        )
                    } else {
                        Pair(physW * 0.5f, physH * 0.52f)
                    }
                    val swipeY = (physH * 0.24f).coerceIn(160f, 620f)
                    val swipeX = (physW * 0.30f).coerceIn(140f, 440f)
                    val (x1, y1, x2, y2) = if (kotlin.math.abs(dy) >= kotlin.math.abs(dx)) {
                        val top = (cy - swipeY).coerceAtLeast(marginY)
                        val bottom = (cy + swipeY).coerceAtMost(physH - marginY)
                        if (dy >= 0f) {
                            listOf(cx, bottom, cx, top)
                        } else {
                            listOf(cx, top, cx, bottom)
                        }
                    } else {
                        val left = (cx - swipeX).coerceAtLeast(marginX)
                        val right = (cx + swipeX).coerceAtMost(physW - marginX)
                        if (dx >= 0f) {
                            listOf(right, cy, left, cy)
                        } else {
                            listOf(left, cy, right, cy)
                        }
                    }
                    dispatchSwipe(x1, y1, x2, y2, 340L) { ok ->
                        callback(mapOf("ok" to ok, "via" to "hid-events"))
                    }
                }

                "type" -> {
                    val text = (args["text"] as? String).orEmpty()
                    val elemN = (args["element"] as? Number)?.toInt()
                    val submit = args["submit"] as? Boolean ?: false
                    typeText(text, elemN, submit, callback)
                }

                "press" -> {
                    val key = (args["key"] as? String)?.lowercase()?.trim().orEmpty()
                    val ok = handleKeyPress(key)
                    callback(mapOf("ok" to ok, "via" to "ax-press"))
                }

                "open", "open_app" -> {
                    val appName = (args["app"] as? String)?.trim().orEmpty()
                    val launched = launchAppByName(appName)
                    if (launched != null) {
                        callback(mapOf("ok" to true, "via" to "ax-press", "launched" to launched))
                    } else {
                        callback(mapOf("ok" to false, "error" to "no_target_app", "detail" to "App '$appName' not found"))
                    }
                }

                "open_url" -> {
                    val rawUrl = ((args["url"] as? String) ?: (args["app"] as? String) ?: (args["text"] as? String))
                        ?.trim()
                        .orEmpty()
                    val launched = launchUrl(rawUrl)
                    if (launched) {
                        callback(mapOf("ok" to true, "via" to "ax-press", "launched" to rawUrl))
                    } else {
                        callback(mapOf("ok" to false, "error" to "bad_command", "detail" to "Could not open URL '$rawUrl'"))
                    }
                }

                "close_app" -> {
                    val ok = performGlobalAction(GLOBAL_ACTION_HOME)
                    callback(mapOf("ok" to ok, "via" to "ax-press"))
                }

                "get_installed_apps" -> {
                    callback(mapOf("ok" to true, "apps" to listLaunchableAppNames()))
                }

                else -> {
                    callback(mapOf("ok" to false, "error" to "bad_command", "detail" to "Unsupported action: $action"))
                }
            }
        }
    }

    private fun clickElement(elemN: Int, callback: (Map<String, Any?>) -> Unit) {
        val el = lastElements.firstOrNull { it.n == elemN }
        if (el == null) {
            callback(mapOf("ok" to false, "error" to "stale_target"))
            return
        }
        val cx = el.bounds.exactCenterX()
        val cy = el.bounds.exactCenterY()

        // Prefer real 50ms dispatchGesture on Flutter/WebView/Compose surfaces because
        // performAction(ACTION_CLICK) can silently return true without triggering handlers.
        val isNativeAndroidWidget = (el.className.startsWith("android.widget.") ||
            el.className.startsWith("androidx.")) &&
            !el.className.contains("WebView", ignoreCase = true)

        if (isNativeAndroidWidget && el.clickable && el.node != null) {
            val refreshed = try {
                el.node.refresh()
            } catch (_: Exception) {
                false
            }
            if (refreshed) {
                val ok = try {
                    el.node.performAction(AccessibilityNodeInfo.ACTION_CLICK)
                } catch (_: Exception) {
                    false
                }
                if (ok) {
                    drawCanvasView?.showTapRipple(cx, cy)
                    callback(mapOf("ok" to true, "via" to "ax-press"))
                    return
                }
            }
        }

        dispatchTap(cx, cy, 50L) { ok ->
            callback(mapOf("ok" to ok, "via" to "hid-events"))
        }
    }

    private fun longClickElement(elemN: Int, callback: (Map<String, Any?>) -> Unit) {
        val el = lastElements.firstOrNull { it.n == elemN }
        if (el == null) {
            callback(mapOf("ok" to false, "error" to "stale_target"))
            return
        }
        val cx = el.bounds.exactCenterX()
        val cy = el.bounds.exactCenterY()

        val isNativeAndroidWidget = (el.className.startsWith("android.widget.") ||
            el.className.startsWith("androidx.")) &&
            !el.className.contains("WebView", ignoreCase = true)

        if (isNativeAndroidWidget && el.node != null) {
            val refreshed = try {
                el.node.refresh()
            } catch (_: Exception) {
                false
            }
            if (refreshed) {
                val ok = try {
                    el.node.performAction(AccessibilityNodeInfo.ACTION_LONG_CLICK)
                } catch (_: Exception) {
                    false
                }
                if (ok) {
                    drawCanvasView?.showTapRipple(cx, cy)
                    callback(mapOf("ok" to true, "via" to "ax-press"))
                    return
                }
            }
        }

        dispatchTap(cx, cy, 650L) { ok ->
            callback(mapOf("ok" to ok, "via" to "hid-events"))
        }
    }

    private fun clickElementByLabel(
        rawLabel: String,
        isLongClick: Boolean,
        callback: (Map<String, Any?>) -> Unit,
    ) {
        val needle = rawLabel.trim().lowercase()
        if (needle.isEmpty()) {
            callback(mapOf("ok" to false, "error" to "bad_command", "detail" to "Empty label"))
            return
        }

        val (targetBounds, performedAction) = withActiveRoot { root ->
            if (root == null) return@withActiveRoot Pair(null, false)
            var bestNode: AccessibilityNodeInfo? = null
            var bestScore = 0
            val bestBounds = Rect()

            fun consider(node: AccessibilityNodeInfo, score: Int) {
                if (score <= bestScore) return
                val bounds = Rect()
                node.getBoundsInScreen(bounds)
                if (bounds.isEmpty || !node.isVisibleToUser) return
                bestNode?.recycle()
                bestNode = AccessibilityNodeInfo.obtain(node)
                bestScore = score
                bestBounds.set(bounds)
            }

            fun walk(node: AccessibilityNodeInfo?, depth: Int) {
                if (node == null || depth > 28 || node.isPassword) return
                if (node.isVisibleToUser) {
                    val text = node.text?.toString()?.trim()?.lowercase().orEmpty()
                    val desc = node.contentDescription?.toString()?.trim()?.lowercase().orEmpty()
                    val hint = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        node.hintText?.toString()?.trim()?.lowercase().orEmpty()
                    } else {
                        ""
                    }
                    val isInteractive = if (isLongClick) node.isLongClickable else node.isClickable
                    val interactiveBonus = if (isInteractive) 5 else 0
                    for (candidate in listOf(text, desc, hint)) {
                        if (candidate.isEmpty()) continue
                        val score = when {
                            candidate == needle -> 100 + interactiveBonus
                            candidate.startsWith(needle) -> 70 + interactiveBonus
                            candidate.contains(needle) -> 50 + interactiveBonus
                            else -> 0
                        }
                        if (score > 0) consider(node, score)
                    }
                }
                val count = node.childCount
                for (i in 0 until count) {
                    val child = node.getChild(i) ?: continue
                    try {
                        walk(child, depth + 1)
                    } finally {
                        child.recycle()
                    }
                }
            }

            walk(root, 0)
            val matched = bestNode ?: return@withActiveRoot Pair(null, false)
            try {
                // Walk up to the nearest clickable / long-clickable ancestor for native widgets.
                var actionable: AccessibilityNodeInfo? = AccessibilityNodeInfo.obtain(matched)
                var hops = 0
                while (actionable != null && hops < 4) {
                    val okCap = if (isLongClick) actionable.isLongClickable else actionable.isClickable
                    if (okCap) break
                    val parent = actionable.parent
                    actionable.recycle()
                    actionable = parent
                    hops += 1
                }
                val targetNode = actionable ?: AccessibilityNodeInfo.obtain(matched)
                try {
                    val cls = targetNode.className?.toString().orEmpty()
                    val isNative = (cls.startsWith("android.widget.") || cls.startsWith("androidx.")) &&
                        !cls.contains("WebView", ignoreCase = true)
                    val targetBoundsOut = Rect().also { targetNode.getBoundsInScreen(it) }
                    val finalBounds = if (!targetBoundsOut.isEmpty) targetBoundsOut else bestBounds
                    if (isNative) {
                        val actionId = if (isLongClick) {
                            AccessibilityNodeInfo.ACTION_LONG_CLICK
                        } else {
                            AccessibilityNodeInfo.ACTION_CLICK
                        }
                        val ok = try {
                            targetNode.performAction(actionId)
                        } catch (_: Exception) {
                            false
                        }
                        if (ok) {
                            return@withActiveRoot Pair(finalBounds, true)
                        }
                    }
                    Pair(finalBounds, false)
                } finally {
                    targetNode.recycle()
                }
            } finally {
                matched.recycle()
            }
        }

        if (targetBounds == null || targetBounds.isEmpty) {
            callback(
                mapOf(
                    "ok" to false,
                    "error" to "stale_target",
                    "detail" to "Element \"$rawLabel\" not found on screen",
                ),
            )
            return
        }

        val cx = targetBounds.exactCenterX()
        val cy = targetBounds.exactCenterY()
        if (performedAction) {
            drawCanvasView?.showTapRipple(cx, cy)
            callback(mapOf("ok" to true, "via" to "ax-press"))
            return
        }
        dispatchTap(cx, cy, if (isLongClick) 650L else 50L) { ok ->
            callback(mapOf("ok" to ok, "via" to "hid-events"))
        }
    }

    private fun findFirstEditableNode(root: AccessibilityNodeInfo?, depth: Int = 0): AccessibilityNodeInfo? {
        if (root == null || depth > 24) return null
        if (root.isEditable && !root.isPassword && root.isVisibleToUser) {
            return AccessibilityNodeInfo.obtain(root)
        }
        val count = root.childCount
        for (i in 0 until count) {
            val child = root.getChild(i) ?: continue
            val found = try {
                findFirstEditableNode(child, depth + 1)
            } finally {
                child.recycle()
            }
            if (found != null) return found
        }
        return null
    }

    private fun performImeEnter(target: AccessibilityNodeInfo?): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R || target == null) return false
        return try {
            target.refresh()
            target.performAction(AccessibilityNodeInfo.AccessibilityAction.ACTION_IME_ENTER.id)
        } catch (_: Exception) {
            false
        }
    }

    private fun applyPasteFallback(target: AccessibilityNodeInfo, text: String): Boolean {
        if (target.isPassword) return false
        return try {
            val cm = getSystemService(CLIPBOARD_SERVICE) as ClipboardManager
            val previous = cm.primaryClip
            cm.setPrimaryClip(ClipData.newPlainText("voidchat_skydive", text))
            val pasted = target.performAction(AccessibilityNodeInfo.ACTION_PASTE)
            mainHandler.postDelayed({
                try {
                    if (previous != null) {
                        cm.setPrimaryClip(previous)
                    } else if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                        cm.clearPrimaryClip()
                    }
                } catch (_: Exception) {
                }
            }, 150L)
            pasted
        } catch (_: Exception) {
            false
        }
    }

    private fun findSearchSubmitOrSuggestion(root: AccessibilityNodeInfo?, query: String, inputBottomY: Int): AccessibilityNodeInfo? {
        if (root == null) return null
        val qLower = query.trim().lowercase()
        var bestBtn: AccessibilityNodeInfo? = null
        var bestBtnScore = 0
        var bestSuggestion: AccessibilityNodeInfo? = null
        var bestSuggestionScore = 0

        fun walk(node: AccessibilityNodeInfo?, depth: Int) {
            if (node == null || depth > 28 || node.isPassword) return
            if (node.isVisibleToUser && !node.isEditable && node.isClickable) {
                val bounds = Rect()
                node.getBoundsInScreen(bounds)
                if (!bounds.isEmpty) {
                    val text = node.text?.toString()?.trim()?.lowercase().orEmpty()
                    val desc = node.contentDescription?.toString()?.trim()?.lowercase().orEmpty()
                    val resId = node.viewIdResourceName?.substringAfterLast('/')?.trim()?.lowercase().orEmpty()

                    val isActionBtn = resId.contains("search_btn") ||
                        resId.contains("search_go") ||
                        resId.contains("btn_search") ||
                        resId.contains("submit") ||
                        resId.contains("send_btn") ||
                        resId.contains("action_search") ||
                        desc == "search" ||
                        desc == "go" ||
                        desc == "submit" ||
                        desc == "send" ||
                        text == "search" ||
                        text == "go"
                    if (isActionBtn) {
                        val score = if (resId.contains("go") || resId.contains("submit") || desc == "search") 10 else 6
                        if (score > bestBtnScore) {
                            bestBtn?.recycle()
                            bestBtn = AccessibilityNodeInfo.obtain(node)
                            bestBtnScore = score
                        }
                    } else if (qLower.isNotEmpty() && bounds.top >= inputBottomY - 12 &&
                        (text.contains(qLower) || desc.contains(qLower))
                    ) {
                        val score = if (text == qLower || desc == qLower) 10 else 6
                        if (score > bestSuggestionScore) {
                            bestSuggestion?.recycle()
                            bestSuggestion = AccessibilityNodeInfo.obtain(node)
                            bestSuggestionScore = score
                        }
                    }
                }
            }
            val count = node.childCount
            for (i in 0 until count) {
                val child = node.getChild(i) ?: continue
                try {
                    walk(child, depth + 1)
                } finally {
                    child.recycle()
                }
            }
        }

        walk(root, 0)
        return if (bestBtn != null) {
            bestSuggestion?.recycle()
            bestBtn
        } else {
            bestSuggestion
        }
    }

    private fun submitInputWithFallback(
        query: String,
        targetNode: AccessibilityNodeInfo?,
        done: () -> Unit,
    ) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
            done()
            return
        }
        mainHandler.postDelayed({
            var inputBottomY = 0
            withActiveRoot { root ->
                val activeInput = root?.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)
                val submitTarget = activeInput ?: targetNode
                if (submitTarget != null) {
                    val rect = Rect()
                    submitTarget.getBoundsInScreen(rect)
                    inputBottomY = rect.bottom
                    performImeEnter(submitTarget)
                }
                activeInput?.recycle()
            }

            // Wait 260ms and check if the app ignored ACTION_IME_ENTER (e.g. Flipkart / YouTube).
            mainHandler.postDelayed({
                val fallbackBounds = withActiveRoot { root ->
                    val active = root?.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)
                    val stillUnchanged = try {
                        active != null &&
                            active.text?.toString()?.trim().equals(query.trim(), ignoreCase = true)
                    } finally {
                        active?.recycle()
                    }
                    if (!stillUnchanged) return@withActiveRoot null
                    val btn = findSearchSubmitOrSuggestion(root, query, inputBottomY)
                    if (btn != null) {
                        try {
                            val rect = Rect()
                            btn.getBoundsInScreen(rect)
                            val cls = btn.className?.toString().orEmpty()
                            val isNative = (cls.startsWith("android.widget.") || cls.startsWith("androidx.")) &&
                                !cls.contains("WebView", ignoreCase = true)
                            if (isNative && btn.performAction(AccessibilityNodeInfo.ACTION_CLICK)) {
                                return@withActiveRoot Pair(rect, true)
                            }
                            if (!rect.isEmpty) Pair(rect, false) else null
                        } finally {
                            btn.recycle()
                        }
                    } else {
                        null
                    }
                }
                if (fallbackBounds == null) {
                    done()
                    return@postDelayed
                }
                if (fallbackBounds.second) {
                    drawCanvasView?.showTapRipple(
                        fallbackBounds.first.exactCenterX(),
                        fallbackBounds.first.exactCenterY(),
                    )
                    done()
                } else {
                    dispatchTap(
                        fallbackBounds.first.exactCenterX(),
                        fallbackBounds.first.exactCenterY(),
                        50L,
                    ) { done() }
                }
            }, 260L)
        }, 150L)
    }

    private fun typeText(
        text: String,
        elemN: Int?,
        submit: Boolean,
        callback: (Map<String, Any?>) -> Unit,
    ) {
        fun finishType(ok: Boolean, target: AccessibilityNodeInfo?) {
            if (ok && submit) {
                submitInputWithFallback(text, target) {
                    callback(mapOf("ok" to true, "via" to "ax-insert"))
                }
            } else {
                callback(mapOf("ok" to ok, "via" to "ax-insert"))
            }
        }

        fun applySetText(target: AccessibilityNodeInfo?): Boolean {
            if (target == null || target.isPassword) return false
            target.performAction(AccessibilityNodeInfo.ACTION_FOCUS)
            val bundle = Bundle().apply {
                putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, text)
            }
            return target.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, bundle) ||
                applyPasteFallback(target, text)
        }

        fun injectIntoActiveOrEditable(fallbackNode: AccessibilityNodeInfo? = null) {
            val resultNodePair = withActiveRoot { root ->
                val focused = root?.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)
                if (focused != null && !focused.isPassword && focused.isEditable) {
                    val ok = applySetText(focused)
                    return@withActiveRoot Pair(ok, focused)
                }
                focused?.recycle()
                if (fallbackNode != null && try { fallbackNode.refresh() } catch (_: Exception) { false } && fallbackNode.isEditable) {
                    return@withActiveRoot Pair(applySetText(fallbackNode), null)
                }
                val firstEd = findFirstEditableNode(root)
                if (firstEd != null) {
                    val ok = applySetText(firstEd)
                    return@withActiveRoot Pair(ok, firstEd)
                }
                Pair(false, null)
            }
            val ok = resultNodePair.first
            val heldNode = resultNodePair.second
            if (ok && submit) {
                submitInputWithFallback(text, heldNode) {
                    heldNode?.recycle()
                    callback(mapOf("ok" to true, "via" to "ax-insert"))
                }
            } else {
                heldNode?.recycle()
                callback(mapOf("ok" to ok, "via" to "ax-insert"))
            }
        }

        if (elemN != null) {
            val el = lastElements.firstOrNull { it.n == elemN }
            if (el != null) {
                val node = el.node
                val directlyEditable = el.editable &&
                    node != null &&
                    try { node.refresh() && node.isEditable } catch (_: Exception) { false }
                if (directlyEditable && node != null) {
                    if (applySetText(node)) {
                        finishType(true, node)
                        return
                    }
                }

                // Fake search bar / non-editable container (Flipkart, YouTube, Chrome NTP):
                // tap first, wait 350ms for the real EditText to appear, then inject text + submit.
                val clickedNative = if (node != null && el.clickable &&
                    (el.className.startsWith("android.widget.") || el.className.startsWith("androidx.")) &&
                    !el.className.contains("WebView", ignoreCase = true)
                ) {
                    try {
                        node.refresh() && node.performAction(AccessibilityNodeInfo.ACTION_CLICK)
                    } catch (_: Exception) {
                        false
                    }
                } else {
                    false
                }

                if (clickedNative) {
                    drawCanvasView?.showTapRipple(el.bounds.exactCenterX(), el.bounds.exactCenterY())
                    mainHandler.postDelayed({ injectIntoActiveOrEditable(node) }, 350L)
                } else {
                    dispatchTap(el.bounds.exactCenterX(), el.bounds.exactCenterY(), 50L) {
                        mainHandler.postDelayed({ injectIntoActiveOrEditable(node) }, 350L)
                    }
                }
                return
            }
        }

        val focusedHandled = withActiveRoot { root ->
            val focused = root?.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)
            if (focused != null && focused.isEditable) {
                Pair(applySetText(focused), focused)
            } else {
                focused?.recycle()
                null
            }
        }
        if (focusedHandled != null) {
            val ok = focusedHandled.first
            val heldNode = focusedHandled.second
            if (ok && submit) {
                submitInputWithFallback(text, heldNode) {
                    heldNode?.recycle()
                    callback(mapOf("ok" to true, "via" to "ax-insert"))
                }
            } else {
                heldNode?.recycle()
                callback(mapOf("ok" to ok, "via" to "ax-insert"))
            }
            return
        }

        // Fallback: first visible editable element from snapshot.
        val firstEditable = lastElements.firstOrNull { it.editable }
        if (firstEditable?.node != null && try { firstEditable.node.refresh() } catch (_: Exception) { false }) {
            val ok = applySetText(firstEditable.node)
            callback(mapOf("ok" to ok, "via" to "ax-insert"))
            return
        }

        // Final fallback: fresh editable scan across active window root.
        val scannedEditableOk = withActiveRoot { root ->
            val editable = findFirstEditableNode(root)
            if (editable != null) {
                try {
                    applySetText(editable)
                } finally {
                    editable.recycle()
                }
            } else {
                null
            }
        }
        if (scannedEditableOk != null) {
            callback(mapOf("ok" to scannedEditableOk, "via" to "ax-insert"))
            return
        }

        callback(mapOf("ok" to false, "error" to "stale_target", "detail" to "No focused or editable text field found"))
    }

    private fun handleKeyPress(rawKey: String): Boolean {
        val k = rawKey.replace(" ", "")
        return when (k) {
            "back", "escape", "esc", "alt+left", "cmd+[", "ctrl+[" ->
                performGlobalAction(GLOBAL_ACTION_BACK)

            "home", "super", "super_l", "cmd+h", "meta+h" ->
                performGlobalAction(GLOBAL_ACTION_HOME)

            "recents", "overview", "app_switcher", "cmd+tab", "alt+tab" ->
                performGlobalAction(GLOBAL_ACTION_RECENTS)

            "close_app" ->
                performGlobalAction(GLOBAL_ACTION_HOME)

            "notifications", "notification_shade" ->
                performGlobalAction(GLOBAL_ACTION_NOTIFICATIONS)

            "quick_settings" ->
                performGlobalAction(GLOBAL_ACTION_QUICK_SETTINGS)

            "return", "enter", "kp_enter", "search", "go", "done", "send", "submit" -> {
                withActiveRoot { root ->
                    val focused = root?.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)
                    if (focused != null) {
                        try {
                            performImeEnter(focused)
                        } finally {
                            focused.recycle()
                        }
                    } else {
                        val editable = findFirstEditableNode(root)
                        if (editable != null) {
                            try {
                                performImeEnter(editable)
                            } finally {
                                editable.recycle()
                            }
                        } else {
                            false
                        }
                    }
                }
            }

            "ctrl+a", "cmd+a" -> {
                withActiveRoot { root ->
                    val focused = root?.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)
                    if (focused == null) return@withActiveRoot false
                    try {
                        val len = focused.text?.length ?: 0
                        val args = Bundle().apply {
                            putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_START_INT, 0)
                            putInt(AccessibilityNodeInfo.ACTION_ARGUMENT_SELECTION_END_INT, len)
                        }
                        focused.performAction(AccessibilityNodeInfo.ACTION_SET_SELECTION, args)
                    } finally {
                        focused.recycle()
                    }
                }
            }

            "backspace", "delete" -> {
                withActiveRoot { root ->
                    val focused = root?.findFocus(AccessibilityNodeInfo.FOCUS_INPUT)
                    if (focused == null || focused.isPassword) {
                        focused?.recycle()
                        return@withActiveRoot false
                    }
                    try {
                        val cur = focused.text?.toString().orEmpty()
                        val next = if (cur.isNotEmpty()) cur.dropLast(1) else ""
                        val args = Bundle().apply {
                            putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, next)
                        }
                        focused.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)
                    } finally {
                        focused.recycle()
                    }
                }
            }

            else -> false
        }
    }

    private fun dispatchTap(x: Float, y: Float, durationMs: Long, done: (Boolean) -> Unit) {
        drawCanvasView?.showTapRipple(x, y)
        val path = Path().apply { moveTo(x, y) }
        val gesture = GestureDescription.Builder()
            .addStroke(GestureDescription.StrokeDescription(path, 0L, durationMs))
            .build()
        val dispatched = dispatchGesture(
            gesture,
            object : GestureResultCallback() {
                override fun onCompleted(gestureDescription: GestureDescription?) {
                    done(true)
                }

                override fun onCancelled(gestureDescription: GestureDescription?) {
                    done(false)
                }
            },
            null,
        )
        if (!dispatched) done(false)
    }

    private fun dispatchSwipe(
        x1: Float,
        y1: Float,
        x2: Float,
        y2: Float,
        durationMs: Long,
        done: (Boolean) -> Unit,
    ) {
        val path = Path().apply {
            moveTo(x1, y1)
            lineTo(x2, y2)
        }
        val gesture = GestureDescription.Builder()
            .addStroke(GestureDescription.StrokeDescription(path, 0L, durationMs))
            .build()
        val dispatched = dispatchGesture(
            gesture,
            object : GestureResultCallback() {
                override fun onCompleted(gestureDescription: GestureDescription?) {
                    done(true)
                }

                override fun onCancelled(gestureDescription: GestureDescription?) {
                    done(false)
                }
            },
            null,
        )
        if (!dispatched) done(false)
    }

    private fun launchUrl(rawUrl: String): Boolean {
        if (rawUrl.isEmpty()) return false
        val uri = try {
            Uri.parse(rawUrl)
        } catch (_: Exception) {
            return false
        }
        val scheme = uri.scheme?.lowercase().orEmpty()
        if (scheme != "http" && scheme != "https") return false
        val intent = Intent(Intent.ACTION_VIEW, uri).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        val chromePkg = "com.android.chrome"
        if (packageManager.getLaunchIntentForPackage(chromePkg) != null) {
            intent.setPackage(chromePkg)
            try {
                startActivity(intent)
                return true
            } catch (_: Exception) {
                intent.setPackage(null)
            }
        }
        return try {
            startActivity(intent)
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun launchAppByName(rawQuery: String): String? {
        val query = rawQuery.trim().lowercase()
        if (query.isEmpty()) return null
        val normQuery = query.replace(Regex("[^a-z0-9]"), "")

        val pm = packageManager

        // 1) Direct package name launch (e.g. com.android.chrome)
        if (query.contains('.')) {
            val directIntent = pm.getLaunchIntentForPackage(rawQuery.trim())
            if (directIntent != null) {
                directIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED)
                return try {
                    startActivity(directIntent)
                    resolveAppLabel(rawQuery.trim()) ?: rawQuery.trim()
                } catch (_: Exception) {
                    null
                }
            }
        }

        // 2) Well-known Android package aliases for fast deterministic lookup
        val knownAliases = mapOf(
            "chrome" to listOf("com.android.chrome", "com.chrome.beta", "com.chrome.dev"),
            "googlechrome" to listOf("com.android.chrome"),
            "browser" to listOf("com.android.chrome", "org.mozilla.firefox", "com.brave.browser"),
            "whatsapp" to listOf("com.whatsapp", "com.whatsapp.w4b"),
            "instagram" to listOf("com.instagram.android"),
            "insta" to listOf("com.instagram.android"),
            "youtube" to listOf("com.google.android.youtube"),
            "yt" to listOf("com.google.android.youtube"),
            "settings" to listOf("com.android.settings"),
            "gmail" to listOf("com.google.android.gm"),
            "mail" to listOf("com.google.android.gm"),
            "maps" to listOf("com.google.android.apps.maps"),
            "googlemaps" to listOf("com.google.android.apps.maps"),
            "playstore" to listOf("com.android.vending"),
            "play" to listOf("com.android.vending"),
            "phone" to listOf("com.google.android.dialer", "com.android.dialer", "com.samsung.android.dialer"),
            "dialer" to listOf("com.google.android.dialer", "com.android.dialer", "com.samsung.android.dialer"),
            "messages" to listOf("com.google.android.apps.messaging", "com.android.mms", "com.samsung.android.messaging"),
            "sms" to listOf("com.google.android.apps.messaging", "com.android.mms"),
            "clock" to listOf("com.google.android.deskclock", "com.android.deskclock", "com.sec.android.app.clockpackage"),
            "alarm" to listOf("com.google.android.deskclock", "com.android.deskclock"),
            "calculator" to listOf("com.google.android.calculator", "com.android.calculator2", "com.sec.android.app.popupcalculator"),
            "calendar" to listOf("com.google.android.calendar", "com.samsung.android.calendar"),
            "photos" to listOf("com.google.android.apps.photos"),
            "gallery" to listOf("com.google.android.apps.photos", "com.sec.android.gallery3d", "com.miui.gallery"),
            "files" to listOf("com.google.android.apps.nbu.files", "com.android.documentsui"),
            "camera" to listOf("com.google.android.GoogleCamera", "com.android.camera", "com.sec.android.app.camera", "com.oneplus.camera"),
            "spotify" to listOf("com.spotify.music"),
            "telegram" to listOf("org.telegram.messenger"),
            "discord" to listOf("com.discord"),
            "reddit" to listOf("com.reddit.frontpage"),
            "x" to listOf("com.twitter.android"),
            "twitter" to listOf("com.twitter.android"),
            "voidchat" to listOf(packageName),
        )

        val mainIntent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        val activities = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            pm.queryIntentActivities(mainIntent, PackageManager.ResolveInfoFlags.of(0))
        } else {
            @Suppress("DEPRECATION")
            pm.queryIntentActivities(mainIntent, 0)
        }

        val candidates = activities.map { info ->
            val label = info.loadLabel(pm)?.toString()?.trim().orEmpty()
            val labelLower = label.lowercase()
            val labelNorm = labelLower.replace(Regex("[^a-z0-9]"), "")
            Quadruple(label, labelLower, labelNorm, info.activityInfo.packageName)
        }

        val aliasPkgs = knownAliases[normQuery].orEmpty()
        val aliasMatch = aliasPkgs.firstNotNullOfOrNull { pkg ->
            candidates.firstOrNull { it.pkg == pkg }
        }

        val match = candidates.firstOrNull { it.lower == query || (normQuery.isNotEmpty() && it.norm == normQuery) }
            ?: aliasMatch
            ?: candidates.firstOrNull { it.lower.startsWith(query) || (normQuery.isNotEmpty() && it.norm.startsWith(normQuery)) }
            ?: candidates.firstOrNull { it.lower.split(Regex("\\s+")).any { tok -> tok == query } }
            ?: candidates.firstOrNull { it.lower.contains(query) || (normQuery.isNotEmpty() && it.norm.contains(normQuery)) }
            ?: candidates.firstOrNull { it.pkg.lowercase().contains(query) }

        val targetPkg = match?.pkg ?: aliasPkgs.firstOrNull { pm.getLaunchIntentForPackage(it) != null } ?: return null
        val launchIntent = pm.getLaunchIntentForPackage(targetPkg) ?: return null
        launchIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_RESET_TASK_IF_NEEDED)
        return try {
            startActivity(launchIntent)
            match?.label?.ifEmpty { targetPkg } ?: (resolveAppLabel(targetPkg) ?: targetPkg)
        } catch (_: Exception) {
            null
        }
    }

    private data class Quadruple(
        val label: String,
        val lower: String,
        val norm: String,
        val pkg: String,
    )

    private fun listLaunchableAppNames(): List<String> {
        val pm = packageManager
        val mainIntent = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER)
        val activities = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            pm.queryIntentActivities(mainIntent, PackageManager.ResolveInfoFlags.of(0))
        } else {
            @Suppress("DEPRECATION")
            pm.queryIntentActivities(mainIntent, 0)
        }
        return activities
            .mapNotNull { it.loadLabel(pm)?.toString()?.trim()?.takeIf { s -> s.isNotEmpty() } }
            .distinct()
            .sorted()
            .take(80)
    }

    private fun resolveAppLabel(pkg: String?): String? {
        if (pkg.isNullOrBlank()) return null
        return try {
            val ai = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                packageManager.getApplicationInfo(pkg, PackageManager.ApplicationInfoFlags.of(0))
            } else {
                @Suppress("DEPRECATION")
                packageManager.getApplicationInfo(pkg, 0)
            }
            packageManager.getApplicationLabel(ai)?.toString()
        } catch (_: Exception) {
            pkg
        }
    }

    private fun getPhysicalScreenSize(): Pair<Int, Int> {
        val wm = windowManager ?: return Pair(1080, 2400)
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val bounds = wm.currentWindowMetrics.bounds
            Pair(bounds.width().coerceAtLeast(1), bounds.height().coerceAtLeast(1))
        } else {
            val dm = DisplayMetrics()
            @Suppress("DEPRECATION")
            wm.defaultDisplay.getRealMetrics(dm)
            Pair(dm.widthPixels.coerceAtLeast(1), dm.heightPixels.coerceAtLeast(1))
        }
    }

    private fun classifyRole(
        className: String,
        editable: Boolean,
        checkable: Boolean,
        clickable: Boolean,
    ): String {
        val lower = className.lowercase()
        return when {
            editable || lower.contains("edittext") -> "field"
            checkable || lower.contains("switch") || lower.contains("checkbox") -> "toggle"
            lower.contains("button") -> "button"
            lower.contains("imageview") || lower.contains("imagebutton") -> "image"
            lower.contains("textview") -> if (clickable) "button" else "text"
            clickable -> "button"
            else -> "view"
        }
    }

    private fun parseColor(raw: String?): Int {
        if (raw.isNullOrBlank()) return Color.parseColor("#E5E5E5")
        val trimmed = raw.trim().lowercase()
        val named = when (trimmed) {
            "red" -> "#EF4444"
            "orange" -> "#F97316"
            "yellow" -> "#EAB308"
            "green", "mint" -> "#22C55E"
            "teal", "cyan" -> "#E5E5E5"
            "blue" -> "#3B82F6"
            "indigo", "purple" -> "#E5E5E5"
            "pink" -> "#E5E5E5"
            "gray", "grey" -> "#8E8E93"
            "black" -> "#0A0A0A"
            "white" -> "#F5F5F5"
            else -> trimmed
        }
        return try {
            Color.parseColor(named)
        } catch (_: Exception) {
            Color.parseColor("#E5E5E5")
        }
    }

    private fun emitEvent(payload: Map<String, Any?>) {
        mainHandler.post {
            try {
                eventSinkCallback?.invoke(payload)
            } catch (_: Exception) {
            }
        }
    }
}
