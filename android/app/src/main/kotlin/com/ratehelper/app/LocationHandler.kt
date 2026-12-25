package com.ratehelper.app

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.content.Context
import android.content.pm.PackageManager
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Build
import android.os.Bundle
import android.os.CancellationSignal
import android.os.Handler
import android.os.Looper
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.atomic.AtomicBoolean

/**
 * `getCurrentLocation`: one position for the fuel screen's "Nearest" sort.
 * Replies `{lat, lng, accuracy}` or `{error: denied|disabled|unavailable}`.
 */
internal class LocationHandler(private val activity: Activity) {

    companion object {
        const val REQUEST_LOCATION = 4712
        private const val LOCATION_TIMEOUT_MS = 10_000L
        private const val LAST_KNOWN_MAX_AGE_MS = 2 * 60_000L
        private val LOCATION_DENIED = mapOf("error" to "denied")
        private val LOCATION_DISABLED = mapOf("error" to "disabled")
        private val LOCATION_UNAVAILABLE = mapOf("error" to "unavailable")
    }

    private var pendingLocation: MethodChannel.Result? = null

    private fun locationGranted(): Boolean =
        ContextCompat.checkSelfPermission(activity, Manifest.permission.ACCESS_FINE_LOCATION) ==
            PackageManager.PERMISSION_GRANTED ||
            ContextCompat.checkSelfPermission(activity, Manifest.permission.ACCESS_COARSE_LOCATION) ==
            PackageManager.PERMISSION_GRANTED

    fun getCurrentLocation(result: MethodChannel.Result) {
        if (locationGranted()) {
            fetchLocation(result)
            return
        }
        pendingLocation?.success(LOCATION_DENIED)
        pendingLocation = result
        ActivityCompat.requestPermissions(
            activity,
            arrayOf(
                Manifest.permission.ACCESS_FINE_LOCATION,
                Manifest.permission.ACCESS_COARSE_LOCATION,
            ),
            REQUEST_LOCATION,
        )
    }

    /** True when [requestCode] belonged to this handler. */
    fun onRequestPermissionsResult(requestCode: Int): Boolean {
        if (requestCode != REQUEST_LOCATION) return false
        val result = pendingLocation ?: return true
        pendingLocation = null
        if (locationGranted()) fetchLocation(result) else result.success(LOCATION_DENIED)
        return true
    }

    /** From onDestroy: answers a permission dialog that never came back. */
    fun cancelPending() {
        pendingLocation?.let { runCatching { it.success(LOCATION_UNAVAILABLE) } }
        pendingLocation = null
    }

    /**
     * A last-known fix younger than [LAST_KNOWN_MAX_AGE_MS] answers at once.
     * Otherwise every enabled provider is asked for one fix; the first wins,
     * and after [LOCATION_TIMEOUT_MS] a stale last-known still beats nothing.
     */
    @SuppressLint("MissingPermission")
    private fun fetchLocation(result: MethodChannel.Result) {
        val manager = activity.getSystemService(Context.LOCATION_SERVICE) as? LocationManager
        if (manager == null) {
            result.success(LOCATION_UNAVAILABLE)
            return
        }
        try {
            val providers = buildList {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) add(LocationManager.FUSED_PROVIDER)
                add(LocationManager.GPS_PROVIDER)
                add(LocationManager.NETWORK_PROVIDER)
            }.filter { runCatching { manager.isProviderEnabled(it) }.getOrDefault(false) }
            if (providers.isEmpty()) {
                result.success(LOCATION_DISABLED)
                return
            }

            val lastKnown = providers
                .mapNotNull { runCatching { manager.getLastKnownLocation(it) }.getOrNull() }
                .maxByOrNull { it.time }
            if (lastKnown != null &&
                System.currentTimeMillis() - lastKnown.time <= LAST_KNOWN_MAX_AGE_MS
            ) {
                result.success(locationReply(lastKnown))
                return
            }

            val replied = AtomicBoolean(false)
            val handler = Handler(Looper.getMainLooper())
            // One signal per provider: a CancellationSignal holds a single cancel
            // listener, so a shared one only ever cancelled the last request.
            val signals = mutableListOf<CancellationSignal>()
            val listeners = mutableListOf<LocationListener>()
            var emptyAnswers = 0

            fun finish(location: Location?) {
                if (!replied.compareAndSet(false, true)) return
                handler.removeCallbacksAndMessages(null)
                signals.forEach { runCatching { it.cancel() } }
                listeners.forEach { runCatching { manager.removeUpdates(it) } }
                val best = location ?: lastKnown
                result.success(if (best != null) locationReply(best) else LOCATION_UNAVAILABLE)
            }

            fun onAnswer(location: Location?) {
                if (location != null) {
                    finish(location)
                } else if (++emptyAnswers >= providers.size) {
                    finish(null)
                }
            }

            handler.postDelayed({ finish(null) }, LOCATION_TIMEOUT_MS)
            for (provider in providers) {
                try {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                        val signal = CancellationSignal().also { signals += it }
                        manager.getCurrentLocation(provider, signal, activity.mainExecutor) { onAnswer(it) }
                    } else {
                        // Old platforms declare every callback abstract.
                        val listener = object : LocationListener {
                            override fun onLocationChanged(location: Location) = onAnswer(location)
                            override fun onProviderEnabled(provider: String) {}
                            override fun onProviderDisabled(provider: String) = onAnswer(null)
                            @Deprecated("Deprecated in Java")
                            override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {}
                        }
                        listeners += listener
                        @Suppress("DEPRECATION")
                        manager.requestSingleUpdate(provider, listener, Looper.getMainLooper())
                    }
                } catch (e: Exception) {
                    onAnswer(null)
                }
            }
        } catch (e: SecurityException) {
            result.success(LOCATION_DENIED)
        } catch (e: Exception) {
            result.success(LOCATION_UNAVAILABLE)
        }
    }

    private fun locationReply(location: Location): Map<String, Any> = mapOf(
        "lat" to location.latitude,
        "lng" to location.longitude,
        "accuracy" to location.accuracy.toDouble(),
    )
}
