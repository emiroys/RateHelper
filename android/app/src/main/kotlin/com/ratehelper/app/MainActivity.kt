package com.ratehelper.app

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.os.Build
import android.os.Bundle
import androidx.core.content.ContextCompat
import flutter.overlay.window.flutter_overlay_window.OverlayService
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Hosts the `com.ratehelper.app/system` channel. The work itself lives in
 * the focused handlers below; this class only dispatches calls and routes
 * activity / permission results to them.
 */
class MainActivity : FlutterActivity() {

    private val channelName = "com.ratehelper.app/system"
    private var methodChannel: MethodChannel? = null

    private val io = BackgroundIo()
    private val systemSettings = SystemSettingsHandler(this)
    private val locationHandler = LocationHandler(this)
    private val backupFiles = BackupFileHandler(this, io)
    private val screenshots = ScreenshotPicker(this, io)
    private val updateInstaller = UpdateInstaller(this, io)

    private val mediaKeyReceiver = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == TapDelivery.ACTION_MEDIA_KEY_INCREMENT) {
                val key = intent.getStringExtra("key") ?: return
                methodChannel?.invokeMethod("onMediaKeyIncrement", key)
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Only this activity starts the overlay, so the hook is in place
        // before OverlayService can post its first notification.
        OverlayService.notificationDecorator = ShadeControls
        val filter = IntentFilter(TapDelivery.ACTION_MEDIA_KEY_INCREMENT)
        ContextCompat.registerReceiver(
            this,
            mediaKeyReceiver,
            filter,
            ContextCompat.RECEIVER_NOT_EXPORTED,
        )
    }

    override fun onDestroy() {
        // Answer while the engine is still attached.
        systemSettings.cancelPending()
        locationHandler.cancelPending()
        backupFiles.cancelPending()
        screenshots.cancelPending()
        // Answers every background job still in flight; their late results
        // are dropped, so each Result is replied exactly once.
        io.shutdown()
        super.onDestroy()
        runCatching { unregisterReceiver(mediaKeyReceiver) }
        methodChannel = null
    }

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (backupFiles.onActivityResult(requestCode, resultCode, data)) return
        screenshots.onActivityResult(requestCode, resultCode, data)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (systemSettings.onRequestPermissionsResult(requestCode)) return
        locationHandler.onRequestPermissionsResult(requestCode)
    }

    private fun deviceDiagnostics(): Map<String, Any> {
        val pkgInfo = runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                packageManager.getPackageInfo(
                    packageName,
                    PackageManager.PackageInfoFlags.of(0),
                )
            } else {
                @Suppress("DEPRECATION")
                packageManager.getPackageInfo(packageName, 0)
            }
        }.getOrNull()
        val versionName = pkgInfo?.versionName ?: ""
        // longVersionCode is API 28+; minSdk is 26.
        val buildNumber = pkgInfo?.let { UpdateInstaller.versionCodeOf(it).toString() } ?: ""
        return mapOf(
            "manufacturer" to (Build.MANUFACTURER ?: ""),
            "model" to (Build.MODEL ?: ""),
            "androidRelease" to (Build.VERSION.RELEASE ?: ""),
            "sdkInt" to Build.VERSION.SDK_INT,
            "appVersion" to versionName,
            "buildNumber" to buildNumber,
        )
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        val channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
        methodChannel = channel

        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "manufacturer" -> result.success(Build.MANUFACTURER ?: "")

                // ABIs this device runs, most preferred first, so the Dart
                // updater can pick the matching per-ABI APK.
                "supportedAbis" -> result.success(Build.SUPPORTED_ABIS.toList())

                "isIgnoringBatteryOptimizations" -> {
                    result.success(systemSettings.isIgnoringBatteryOptimizations())
                }

                "openBatteryOptimizationSettings" -> {
                    result.success(systemSettings.openBatteryOptimizationSettings())
                }

                "openAppDetails" -> {
                    result.success(systemSettings.openAppDetails())
                }

                "isAccessibilityServiceEnabled" -> {
                    result.success(systemSettings.isMediaKeyServiceEnabled())
                }

                "openAccessibilitySettings" -> {
                    result.success(systemSettings.openAccessibilitySettings())
                }

                "areNotificationsAllowed" -> result.success(systemSettings.notificationsAllowed())

                "requestNotificationPermission" -> systemSettings.requestNotificationPermission(result)

                "openNotificationSettings" -> result.success(systemSettings.openNotificationSettings())

                "openExternalUrl" -> {
                    result.success(systemSettings.openExternalUrl(call.argument<String>("url")))
                }

                "getCurrentLocation" -> locationHandler.getCurrentLocation(result)

                "peekPendingTaps" -> {
                    val prefs = getSharedPreferences(
                        TapDelivery.PENDING_TAPS_PREFS,
                        Context.MODE_PRIVATE
                    )
                    val accepted = prefs.getInt("accepted", 0)
                    val rejected = prefs.getInt("rejected", 0)
                    result.success(mapOf("accepted" to accepted, "rejected" to rejected))
                }

                "ackPendingTaps" -> {
                    val ackAccepted = (call.argument<Int>("accepted") ?: 0).coerceAtLeast(0)
                    val ackRejected = (call.argument<Int>("rejected") ?: 0).coerceAtLeast(0)
                    val prefs = getSharedPreferences(
                        TapDelivery.PENDING_TAPS_PREFS,
                        Context.MODE_PRIVATE
                    )
                    val curAccepted = prefs.getInt("accepted", 0)
                    val curRejected = prefs.getInt("rejected", 0)
                    val ok = prefs.edit()
                        .putInt("accepted", (curAccepted - ackAccepted).coerceAtLeast(0))
                        .putInt("rejected", (curRejected - ackRejected).coerceAtLeast(0))
                        .commit()
                    result.success(ok)
                }

                "saveBackupFile" -> {
                    backupFiles.saveBackupFile(
                        call.argument<String>("fileName"),
                        call.argument<String>("content"),
                        result,
                    )
                }

                "pickBackupFile" -> backupFiles.pickBackupFile(result)

                "pickBugScreenshot" -> screenshots.pickBugScreenshot(result)

                "deviceDiagnostics" -> result.success(deviceDiagnostics())

                "canInstallPackages" -> result.success(updateInstaller.canInstallPackages())

                "openInstallPermissionSettings" -> {
                    result.success(systemSettings.openInstallPermissionSettings())
                }

                "inspectUpdateApk" -> {
                    updateInstaller.inspectUpdateApk(call.argument<String>("path"), result)
                }

                "installApk" -> {
                    updateInstaller.installApk(call.argument<String>("path"), result)
                }

                else -> result.notImplemented()
            }
        }
    }
}
