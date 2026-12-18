package com.superxd.superxd

import android.graphics.Bitmap
import android.os.Handler
import android.os.HandlerThread
import android.os.Looper
import android.util.Log
import android.view.PixelCopy
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.View
import android.view.ViewGroup
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.ImageView
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.renderer.FlutterUiDisplayListener
import io.flutter.plugin.common.MethodChannel

// 前台熄屏 / 切后台再返回时的 Surface 恢复守护：
// 1. FlutterActivity.onStop() 会把 FlutterView 设为 GONE 并销毁 SurfaceView，露出浅色 windowBackground；
//    解锁重建 Surface 时，若 paused→resumed 瞬间的帧门控把引擎首帧吃掉，SurfaceHolderCallbackCompat 会白屏死等 3–5 秒。
// 2. 在 onPause（Surface 尚存活）异步用半分辨率 RGB_565 PixelCopy 抓取纯内存尾帧（~1.7MB、不落盘、不阻主线程），
//    onStop 时盖在 content 顶层遮住空白底色；一旦 onFlutterUiDisplayed 回调首帧上屏立即移除并回收（附 1.2s 安全兜底）。
// 3. 监听 SurfaceHolder.Callback 及 onStart / onResume / onWindowFocusChanged，只要 Flutter 尚未显示即经 superxd/native_ui
//    发送 surfaceWake，由 Dart 调用 SchedulerBinding.scheduleForcedFrame() 立即绕过 _framesEnabled 提交首帧。
class ResumeSurfaceGuard(private val activity: FlutterActivity) {
    private val mainHandler = Handler(Looper.getMainLooper())
    private var engine: FlutterEngine? = null
    private var nativeUi: MethodChannel? = null
    private var workerThread: HandlerThread? = null
    private var workerHandler: Handler? = null

    private var observedSurface: SurfaceView? = null
    private var pendingSnapshot: Bitmap? = null
    private var coverView: ImageView? = null
    private var everDisplayed = false
    private var resumed = false
    private var stopped = false
    private var snapshotGeneration = 0L
    private var capturingGeneration = -1L
    private var closed = false
    private var privacyMode = false
    private var addedSecureFlag = false

    private val isCapturingCurrent: Boolean
        get() = capturingGeneration == snapshotGeneration && capturingGeneration >= 0L

    private fun invalidateSnapshots() {
        snapshotGeneration++
        capturingGeneration = -1L
    }

    private val fallbackDismiss = Runnable { dismissCover() }
    private val wakeFollowUp1 = Runnable { requestWakeIfNeeded() }
    private val wakeFollowUp2 = Runnable { requestWakeIfNeeded() }

    private val uiDisplayListener = object : FlutterUiDisplayListener {
        override fun onFlutterUiDisplayed() {
            mainHandler.post {
                everDisplayed = true
                cancelPendingWakes()
                dismissCover()
            }
        }

        override fun onFlutterUiNoLongerDisplayed() = Unit
    }

    private val surfaceCallback = object : SurfaceHolder.Callback {
        override fun surfaceCreated(holder: SurfaceHolder) {
            requestWakeIfNeeded()
        }

        override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) {
            if (width > 0 && height > 0) requestWakeIfNeeded()
        }

        override fun surfaceDestroyed(holder: SurfaceHolder) = Unit
    }

    fun attach(flutterEngine: FlutterEngine, channel: MethodChannel) {
        invalidateSnapshots()
        detachEngineListeners()
        engine = flutterEngine
        nativeUi = channel
        flutterEngine.renderer.addIsDisplayingFlutterUiListener(uiDisplayListener)
        if (flutterEngine.renderer.isDisplayingFlutterUi) everDisplayed = true
        mainHandler.post { attachSurfaceObserver() }
    }

    fun onStart() {
        stopped = false
        attachSurfaceObserver()
        requestWakeIfNeeded()
    }

    fun onResume() {
        resumed = true
        stopped = false
        attachSurfaceObserver()
        val displaying = engine?.renderer?.isDisplayingFlutterUi == true
        if (displaying) {
            cancelPendingWakes()
            invalidateSnapshots()
            dismissCover()
            recyclePendingSnapshot()
            return
        }
        requestWakeIfNeeded()
        // 卓易通等容器上 SurfaceView 重建可能略晚于 onResume，补发两次轻唤醒（首帧上屏即自动取消）。
        mainHandler.removeCallbacks(wakeFollowUp1)
        mainHandler.removeCallbacks(wakeFollowUp2)
        mainHandler.postDelayed(wakeFollowUp1, 48L)
        mainHandler.postDelayed(wakeFollowUp2, 160L)
        armFallbackDismiss()
    }

    fun onWindowFocusChanged(hasFocus: Boolean) {
        if (!hasFocus) return
        val displaying = engine?.renderer?.isDisplayingFlutterUi == true
        if (displaying) {
            dismissCover()
        } else {
            requestWakeIfNeeded()
        }
    }

    // [人工决策-2026-12-18 17:20:23] 5A 隐身页显示前丢弃旧尾帧。dismissCover 同时使在途的 PixelCopy 回调过期。
    fun setPrivacyMode(enabled: Boolean) {
        if (privacyMode == enabled) return
        val secure = WindowManager.LayoutParams.FLAG_SECURE
        val window = activity.window
        if (enabled) {
            dismissCover()
            recyclePendingSnapshot()
            addedSecureFlag = window.attributes.flags and secure == 0
            if (addedSecureFlag) window.addFlags(secure)
        } else if (addedSecureFlag) {
            window.clearFlags(secure)
            addedSecureFlag = false
        }
        privacyMode = enabled
    }

    fun onPause() {
        resumed = false
        cancelPendingWakes()
        if (!privacyMode) captureSnapshot()
    }

    fun onStop() {
        stopped = true
        cancelPendingWakes()
        mainHandler.removeCallbacks(fallbackDismiss)
        showCoverIfAvailable()
    }

    fun onConfigurationChanged() {
        // 旋转或系统深浅色切换后递增快照代次，丢弃任何尚在途中的旧 PixelCopy 回调并清理旧尾帧，避免尺寸错配误盖。
        invalidateSnapshots()
        dismissCover()
        recyclePendingSnapshot()
    }

    fun close() {
        closed = true
        invalidateSnapshots()
        cancelPendingWakes()
        mainHandler.removeCallbacks(fallbackDismiss)
        detachEngineListeners()
        detachSurfaceObserver()
        dismissCover()
        recyclePendingSnapshot()
        synchronized(this) {
            workerHandler = null
            workerThread?.quitSafely()
            workerThread = null
        }
    }

    @Synchronized
    private fun copyHandler(): Handler? {
        if (closed) return null
        var handler = workerHandler
        if (handler == null) {
            val thread = HandlerThread("ResumeSnapshot").apply { start() }
            workerThread = thread
            handler = Handler(thread.looper)
            workerHandler = handler
        }
        return handler
    }

    private fun attachSurfaceObserver() {
        if (closed || activity.isFinishing || activity.isDestroyed) return
        val decor = activity.window?.decorView ?: return
        val surface = surfaceOf(decor) ?: return
        if (surface === observedSurface) return
        detachSurfaceObserver()
        observedSurface = surface
        surface.holder.addCallback(surfaceCallback)
    }

    private fun detachSurfaceObserver() {
        observedSurface?.holder?.removeCallback(surfaceCallback)
        observedSurface = null
    }

    private fun detachEngineListeners() {
        engine?.renderer?.removeIsDisplayingFlutterUiListener(uiDisplayListener)
        engine = null
        nativeUi = null
    }

    private fun requestWakeIfNeeded() {
        if (closed || !everDisplayed || activity.isFinishing || activity.isDestroyed) return
        val currentEngine = engine ?: return
        if (currentEngine.renderer.isDisplayingFlutterUi) return
        try {
            nativeUi?.invokeMethod("surfaceWake", null)
        } catch (error: Exception) {
            Log.w(TAG, "action=surface_wake failed", error)
        }
    }

    private fun cancelPendingWakes() {
        mainHandler.removeCallbacks(wakeFollowUp1)
        mainHandler.removeCallbacks(wakeFollowUp2)
    }

    private fun armFallbackDismiss() {
        mainHandler.removeCallbacks(fallbackDismiss)
        if (coverView != null) {
            mainHandler.postDelayed(fallbackDismiss, FALLBACK_DISMISS_MS)
        }
    }

    private fun captureSnapshot() {
        if (closed || isCapturingCurrent || !everDisplayed || activity.isFinishing || activity.isDestroyed) return
        val currentEngine = engine ?: return
        if (!currentEngine.renderer.isDisplayingFlutterUi) return
        val decor = activity.window?.decorView ?: return
        val surface = surfaceOf(decor) ?: return
        if (surface.width <= 0 || surface.height <= 0 || !surface.holder.surface.isValid) return
        val handler = copyHandler() ?: return

        val copyWidth = (surface.width / 2).coerceAtLeast(1)
        val copyHeight = (surface.height / 2).coerceAtLeast(1)
        val bitmap = try {
            Bitmap.createBitmap(copyWidth, copyHeight, Bitmap.Config.RGB_565)
        } catch (_: OutOfMemoryError) {
            return
        }
        val captureGeneration = snapshotGeneration
        capturingGeneration = captureGeneration
        try {
            PixelCopy.request(surface, bitmap, { code ->
                mainHandler.post {
                    if (capturingGeneration == captureGeneration) capturingGeneration = -1L
                    if (privacyMode || captureGeneration != snapshotGeneration || code != PixelCopy.SUCCESS || closed || activity.isFinishing || activity.isDestroyed || (resumed && !stopped)) {
                        bitmap.recycle()
                        return@post
                    }
                    replacePendingSnapshot(bitmap)
                    if (stopped) showCoverIfAvailable()
                }
            }, handler)
        } catch (error: IllegalArgumentException) {
            if (capturingGeneration == captureGeneration) capturingGeneration = -1L
            bitmap.recycle()
            Log.w(TAG, "action=snapshot failed", error)
        } catch (error: IllegalStateException) {
            if (capturingGeneration == captureGeneration) capturingGeneration = -1L
            bitmap.recycle()
            Log.w(TAG, "action=snapshot failed", error)
        }
    }

    private fun replacePendingSnapshot(bitmap: Bitmap) {
        val old = pendingSnapshot
        pendingSnapshot = bitmap
        // 若旧图正挂在 coverView 上，先换图再回收。
        coverView?.setImageBitmap(bitmap)
        if (old != null && old !== bitmap && !old.isRecycled) old.recycle()
    }

    private fun recyclePendingSnapshot() {
        val old = pendingSnapshot
        pendingSnapshot = null
        if (old != null && !old.isRecycled) old.recycle()
    }

    private fun showCoverIfAvailable() {
        if (closed || activity.isFinishing || activity.isDestroyed) return
        val snapshot = pendingSnapshot ?: return
        if (snapshot.isRecycled) return
        val root = activity.findViewById<FrameLayout>(android.R.id.content) ?: return
        val view = coverView ?: ImageView(activity).apply {
            scaleType = ImageView.ScaleType.FIT_XY
            isClickable = false
            isFocusable = false
            importantForAccessibility = View.IMPORTANT_FOR_ACCESSIBILITY_NO
            coverView = this
        }
        view.setImageBitmap(snapshot)
        if (view.parent == null) {
            root.addView(
                view,
                FrameLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT,
                    ViewGroup.LayoutParams.MATCH_PARENT,
                ),
            )
        }
        view.bringToFront()
    }

    private fun dismissCover() {
        mainHandler.removeCallbacks(fallbackDismiss)
        invalidateSnapshots()
        val view = coverView ?: return
        coverView = null
        view.setImageDrawable(null)
        (view.parent as? ViewGroup)?.removeView(view)
        recyclePendingSnapshot()
    }

    private fun surfaceOf(view: View): SurfaceView? {
        if (view is SurfaceView) return view
        if (view !is ViewGroup) return null
        for (index in 0 until view.childCount) {
            surfaceOf(view.getChildAt(index))?.let { return it }
        }
        return null
    }

    private companion object {
        const val TAG = "ResumeSurfaceGuard"
        const val FALLBACK_DISMISS_MS = 1200L
    }
}
