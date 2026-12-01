package org.localsend.localsend_app.remote

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.content.Context
import android.graphics.Path
import android.os.Build
import android.util.DisplayMetrics
import android.view.WindowManager
import android.view.accessibility.AccessibilityEvent
import kotlin.math.max

class RemoteInputAccessibilityService : AccessibilityService() {
    companion object {
        @Volatile
        var instance: RemoteInputAccessibilityService? = null
            private set

        val isEnabled: Boolean
            get() = instance != null
    }

    override fun onServiceConnected() {
        super.onServiceConnected()
        instance = this
    }

    override fun onAccessibilityEvent(event: AccessibilityEvent?) {
        // No accessibility tree scraping needed; used strictly for authorized remote touch & nav dispatch.
    }

    override fun onInterrupt() {}

    override fun onDestroy() {
        instance = null
        super.onDestroy()
    }

    private fun getScreenDimensions(): Pair<Float, Float> {
        val wm = getSystemService(Context.WINDOW_SERVICE) as WindowManager
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val bounds = wm.currentWindowMetrics.bounds
            Pair(max(1, bounds.width()).toFloat(), max(1, bounds.height()).toFloat())
        } else {
            val dm = DisplayMetrics()
            @Suppress("DEPRECATION")
            wm.defaultDisplay.getRealMetrics(dm)
            Pair(max(1, dm.widthPixels).toFloat(), max(1, dm.heightPixels).toFloat())
        }
    }

    fun dispatchNormalizedTap(normX: Double, normY: Double, durationMs: Long = 55L) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) return
        val (w, h) = getScreenDimensions()
        val x = (normX.coerceIn(0.0, 1.0) * (w - 1f)).toFloat()
        val y = (normY.coerceIn(0.0, 1.0) * (h - 1f)).toFloat()
        val path = Path().apply { moveTo(x, y) }
        val stroke = GestureDescription.StrokeDescription(path, 0L, durationMs.coerceIn(20L, 1200L))
        dispatchGesture(GestureDescription.Builder().addStroke(stroke).build(), null, null)
    }

    fun dispatchNormalizedSwipe(
        normX1: Double,
        normY1: Double,
        normX2: Double,
        normY2: Double,
        durationMs: Long = 240L
    ) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.N) return
        val (w, h) = getScreenDimensions()
        val x1 = (normX1.coerceIn(0.0, 1.0) * (w - 1f)).toFloat()
        val y1 = (normY1.coerceIn(0.0, 1.0) * (h - 1f)).toFloat()
        val x2 = (normX2.coerceIn(0.0, 1.0) * (w - 1f)).toFloat()
        val y2 = (normY2.coerceIn(0.0, 1.0) * (h - 1f)).toFloat()
        val path = Path().apply {
            moveTo(x1, y1)
            lineTo(x2, y2)
        }
        val stroke = GestureDescription.StrokeDescription(path, 0L, durationMs.coerceIn(60L, 1500L))
        dispatchGesture(GestureDescription.Builder().addStroke(stroke).build(), null, null)
    }

    fun performNavAction(action: String) {
        when (action) {
            "back" -> performGlobalAction(GLOBAL_ACTION_BACK)
            "home" -> performGlobalAction(GLOBAL_ACTION_HOME)
            "recents" -> performGlobalAction(GLOBAL_ACTION_RECENTS)
            "notifications" -> performGlobalAction(GLOBAL_ACTION_NOTIFICATIONS)
            "lockScreen" -> {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                    performGlobalAction(GLOBAL_ACTION_LOCK_SCREEN)
                }
            }
        }
    }
}
