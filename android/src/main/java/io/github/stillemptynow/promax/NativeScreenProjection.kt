package io.github.stillemptynow.promax

import android.hardware.display.DisplayManager
import android.hardware.display.VirtualDisplay
import android.media.projection.MediaProjection
import android.os.Handler
import android.os.Looper
import android.view.Surface

/**
 * One live, already user-authorized projection. All operations run on the main thread.
 * Construct only after the system picker succeeds and the mediaProjection foreground service
 * is running. Caller owns the WebRTC input Surface and must resize its buffer before the
 * display is resized. Do not use a recording Surface, persist a token or reconnect invisibly.
 */
internal class NativeScreenProjection(
    private val projection: MediaProjection,
    private val size: ScreenShareSize,
    private val surface: Surface,
    private val resizeInput: (Int, Int) -> Unit,
    private val onClosed: () -> Unit,
) : AutoCloseable {
    private var display: VirtualDisplay? = null
    private var attempted = false
    private var ended = false
    private var registered = false
    private var dpi = 0

    private val events = object : MediaProjection.Callback() {
        override fun onStop() = end(stopProjection = false)
        override fun onCapturedContentResize(width: Int, height: Int) {
            val current = display ?: return
            if (ended || width < 2 || height < 2) return
            val (w, h) = size.fit(width, height)
            try {
                resizeInput(w, h)
                current.resize(w, h, dpi)
            } catch (failure: RuntimeException) {
                close()
            }
        }
    }

    fun start(width: Int, height: Int, densityDpi: Int) {
        check(Looper.myLooper() == Looper.getMainLooper())
        check(!attempted && !ended) { "A fresh picker grant is required" }
        attempted = true
        try {
            require(densityDpi > 0 && surface.isValid)
            val (w, h) = size.fit(width, height)
            dpi = densityDpi
            projection.registerCallback(events, Handler(Looper.getMainLooper()))
            registered = true
            resizeInput(w, h)
            check(!ended)
            display = checkNotNull(projection.createVirtualDisplay(
                "ProMax screen share", w, h, dpi,
                DisplayManager.VIRTUAL_DISPLAY_FLAG_AUTO_MIRROR, surface, null, null,
            ))
        } catch (failure: RuntimeException) {
            close()
            throw failure
        }
    }

    override fun close() = end(stopProjection = true)

    private fun end(stopProjection: Boolean) {
        check(Looper.myLooper() == Looper.getMainLooper())
        if (ended) return
        ended = true
        val current = display
        display = null
        try {
            try { current?.release() } finally {
                if (registered) projection.unregisterCallback(events)
            }
        } finally {
            try { if (stopProjection) projection.stop() } finally { onClosed() }
        }
    }
}
