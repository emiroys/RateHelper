package com.ratehelper.app

import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import flutter.overlay.window.flutter_overlay_window.OverlayService
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.plugin.common.BasicMessageChannel
import io.flutter.plugin.common.JSONMessageCodec
import java.util.concurrent.atomic.AtomicBoolean

/**
 * One accept/reject tap from outside the Flutter UI (steering wheel,
 * notification shade) into the counters. Every caller goes through here so
 * the delivery rules live in one place.
 *
 * A tap is either confirmed by the overlay isolate or parked in the pending
 * store, and a late overlay confirmation takes the parked copy back out.
 * That is close to, but not strictly, exactly-once: see [deliver] for the
 * one remaining double-count window.
 */
object TapDelivery {

    const val PENDING_TAPS_PREFS = "ratehelper_pending_taps"
    const val ACTION_MEDIA_KEY_INCREMENT = "com.ratehelper.app.MEDIA_KEY_INCREMENT"

    private const val OVERLAY_ENGINE_TAG = "myCachedEngine"
    private const val OVERLAY_MESSENGER_CHANNEL = "x-slayer/overlay_messenger"

    /// A live overlay isolate answers on the platform thread after the
    /// counter delta is on disk. Anything slower than this is a wedged or
    /// half-destroyed engine, so the tap goes to the pending store.
    private const val OVERLAY_ACK_TIMEOUT_MS = 1200L

    /// After the timeout parks a tap, Home is nudged only after this extra
    /// grace period, so a slightly late overlay ack can still take the
    /// parked copy back before Home drains it.
    private const val LATE_ACK_GRACE_MS = 1500L

    private val handler = Handler(Looper.getMainLooper())

    /**
     * Counts [key] (`accepted` or `rejected`). [onSettled] runs once, on the
     * main thread, as soon as the overlay acknowledged the tap or it was
     * written to the pending store, whichever happens first.
     *
     * If the timeout parked the tap and the overlay's `true` reply arrives
     * later, the overlay has already counted it, so the parked copy is
     * removed again. Remaining window: when Home drains the pending store
     * (peek, then ack) after the timeout but before that late reply, the tap
     * is counted twice. Delaying the Home nudge by [LATE_ACK_GRACE_MS] keeps
     * this window small (Home can still drain on its own resume in between);
     * closing it fully would need one transaction across both isolates.
     */
    fun deliver(context: Context, key: String, onSettled: (() -> Unit)? = null) {
        val app = context.applicationContext
        if (Looper.myLooper() != Looper.getMainLooper()) {
            handler.post { deliver(app, key, onSettled) }
            return
        }

        val channel = liveOverlayChannel()
        if (channel == null) {
            if (recordPendingTap(app, key)) nudgeHome(app, key)
            onSettled?.invoke()
            return
        }

        // send() is fire-and-forget: it succeeds against an engine that was
        // destroyed a moment ago and the tap disappears. Treat the message as
        // delivered only once the overlay isolate answers `true` (delta on
        // disk), and fall back to the pending store otherwise. Whichever
        // comes first settles the tap; a late `true` after the fallback
        // compensates below. Everything here runs on the main thread
        // (handler callbacks and platform-thread replies).
        val settled = AtomicBoolean(false)
        val parkedByFallback = AtomicBoolean(false)
        val nudge = Runnable { nudgeHome(app, key) }
        val fallback = Runnable {
            if (settled.compareAndSet(false, true)) {
                if (recordPendingTap(app, key)) {
                    parkedByFallback.set(true)
                    handler.postDelayed(nudge, LATE_ACK_GRACE_MS)
                }
                onSettled?.invoke()
            }
        }
        handler.postDelayed(fallback, OVERLAY_ACK_TIMEOUT_MS)
        try {
            channel.send(mapOf("action" to "media_key_increment", "key" to key)) { reply ->
                if (!settled.compareAndSet(false, true)) {
                    // The fallback won. A late `true` means the overlay
                    // counted the tap as well, so take the parked copy back.
                    if (reply == true && parkedByFallback.compareAndSet(true, false)) {
                        handler.removeCallbacks(nudge)
                        unparkPendingTap(app, key)
                    }
                    return@send
                }
                handler.removeCallbacks(fallback)
                if (reply == true) {
                    onSettled?.invoke()
                } else {
                    // Echo / false / unexpected: the delta was not confirmed
                    // on disk, so park the tap for reconciliation.
                    if (recordPendingTap(app, key)) nudgeHome(app, key)
                    onSettled?.invoke()
                }
            }
        } catch (e: Exception) {
            if (settled.compareAndSet(false, true)) {
                handler.removeCallbacks(fallback)
                if (recordPendingTap(app, key)) nudgeHome(app, key)
                onSettled?.invoke()
            }
        }
    }

    /**
     * The overlay messenger, or null when nothing is listening. `isRunning`
     * alone is not enough: OverlayService flips it and destroys the engine in
     * separate steps, so the cache can still hand back an engine whose isolate
     * has already stopped executing Dart.
     */
    private fun liveOverlayChannel(): BasicMessageChannel<Any>? {
        if (!OverlayService.isRunning) return null
        return try {
            val engine = FlutterEngineCache.getInstance().get(OVERLAY_ENGINE_TAG)
            if (engine == null || !engine.dartExecutor.isExecutingDart) {
                null
            } else {
                BasicMessageChannel(
                    engine.dartExecutor,
                    OVERLAY_MESSENGER_CHANNEL,
                    JSONMessageCodec.INSTANCE
                )
            }
        } catch (e: Exception) {
            null
        }
    }

    /**
     * Nobody home: persist a tap the app reconciles on next launch/resume.
     * True when the tap is in the store.
     */
    private fun recordPendingTap(context: Context, key: String): Boolean {
        return try {
            val prefs = context.getSharedPreferences(PENDING_TAPS_PREFS, Context.MODE_PRIVATE)
            prefs.edit().putInt(key, prefs.getInt(key, 0) + 1).apply()
            true
        } catch (e: Exception) {
            false
        }
    }

    /** Takes back one tap that [recordPendingTap] parked, after a late ack. */
    private fun unparkPendingTap(context: Context, key: String) {
        try {
            val prefs = context.getSharedPreferences(PENDING_TAPS_PREFS, Context.MODE_PRIVATE)
            val current = prefs.getInt(key, 0)
            // Zero means Home already drained it (the window described on
            // [deliver]). Never go negative.
            if (current > 0) {
                prefs.edit().putInt(key, current - 1).commit()
            }
        } catch (e: Exception) {
            return
        }
    }

    /**
     * Nudges MainActivity when it is alive so the counter moves now instead
     * of on the next resume. Home answers by draining the pending store.
     */
    private fun nudgeHome(context: Context, key: String) {
        try {
            context.sendBroadcast(Intent(ACTION_MEDIA_KEY_INCREMENT).apply {
                setPackage(context.packageName)
                putExtra("key", key)
            })
        } catch (e: Exception) {
            return
        }
    }
}
