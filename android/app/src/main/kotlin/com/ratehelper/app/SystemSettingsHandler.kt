package com.ratehelper.app

import android.Manifest
import android.accessibilityservice.AccessibilityServiceInfo
import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import android.view.accessibility.AccessibilityManager
import androidx.core.app.ActivityCompat
import androidx.core.app.NotificationManagerCompat
import androidx.core.content.ContextCompat
import io.flutter.plugin.common.MethodChannel

/**
 * Permission prompts and system settings screens: notifications, battery
 * optimization, accessibility, unknown-app installs, app details, and the
 * allowlisted external links.
 */
internal class SystemSettingsHandler(private val activity: Activity) {

    companion object {
        const val REQUEST_POST_NOTIFICATIONS = 4711
    }

    private val packageName: String get() = activity.packageName

    private var pendingNotificationPermission: MethodChannel.Result? = null

    fun isIgnoringBatteryOptimizations(): Boolean {
        val pm = activity.getSystemService(Context.POWER_SERVICE) as PowerManager
        return pm.isIgnoringBatteryOptimizations(packageName)
    }

    /** POST_NOTIFICATIONS on 13+, and the app-level notification switch. */
    fun notificationsAllowed(): Boolean = runCatching {
        val granted = Build.VERSION.SDK_INT < Build.VERSION_CODES.TIRAMISU ||
            ContextCompat.checkSelfPermission(activity, Manifest.permission.POST_NOTIFICATIONS) ==
            PackageManager.PERMISSION_GRANTED
        granted && NotificationManagerCompat.from(activity).areNotificationsEnabled()
    }.getOrDefault(false)

    /**
     * Shows the system prompt when it can help. Below 13 there is no runtime
     * permission, and a user-disabled app switch cannot be prompted for, so
     * both just report the current state.
     */
    fun requestNotificationPermission(result: MethodChannel.Result) {
        if (notificationsAllowed()) {
            result.success(true)
            return
        }
        val needsPrompt = Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            ContextCompat.checkSelfPermission(activity, Manifest.permission.POST_NOTIFICATIONS) !=
            PackageManager.PERMISSION_GRANTED
        if (!needsPrompt) {
            result.success(false)
            return
        }
        // A second request while the first dialog is up must not leave the
        // first Dart Future hanging.
        pendingNotificationPermission?.success(false)
        pendingNotificationPermission = result
        ActivityCompat.requestPermissions(
            activity,
            arrayOf(Manifest.permission.POST_NOTIFICATIONS),
            REQUEST_POST_NOTIFICATIONS,
        )
    }

    /** True when [requestCode] belonged to this handler. */
    fun onRequestPermissionsResult(requestCode: Int): Boolean {
        if (requestCode != REQUEST_POST_NOTIFICATIONS) return false
        val result = pendingNotificationPermission ?: return true
        pendingNotificationPermission = null
        result.success(notificationsAllowed())
        return true
    }

    /** From onDestroy: answers a permission dialog that never came back. */
    fun cancelPending() {
        pendingNotificationPermission?.let { runCatching { it.success(notificationsAllowed()) } }
        pendingNotificationPermission = null
    }

    /**
     * Only the links the app itself builds (contact row, fuel directions) are
     * accepted, so the channel cannot be used to fire arbitrary intents.
     */
    private fun isAllowedExternalUrl(uri: Uri): Boolean {
        if (uri.scheme != "https") return false
        val path = uri.path.orEmpty()
        return when (uri.host) {
            "wa.me", "github.com" -> true
            "www.google.com" -> path.startsWith("/maps/dir")
            "waze.com" -> path == "/ul"
            else -> false
        }
    }

    /** Hands an allowlisted https link to WhatsApp, Maps, Waze, or the browser. */
    fun openExternalUrl(url: String?): Boolean {
        if (url.isNullOrBlank()) return false
        val uri = Uri.parse(url)
        if (!isAllowedExternalUrl(uri)) return false
        return try {
            activity.startActivity(
                Intent(Intent.ACTION_VIEW, uri).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
            true
        } catch (e: ActivityNotFoundException) {
            false
        } catch (e: Exception) {
            false
        }
    }

    fun openNotificationSettings(): Boolean {
        runCatching {
            val intent = Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
                putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            activity.startActivity(intent)
            return true
        }
        return openAppDetails()
    }

    fun openAccessibilitySettings(): Boolean {
        return runCatching {
            val intent = Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS).apply {
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            activity.startActivity(intent)
            true
        }.getOrElse {
            openAppDetails()
        }
    }

    fun openInstallPermissionSettings(): Boolean {
        runCatching {
            val intent = Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES).apply {
                data = Uri.parse("package:$packageName")
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            activity.startActivity(intent)
            return true
        }
        return openAppDetails()
    }

    /**
     * Whether the media-key accessibility service is switched on for us.
     *
     * The static `isServiceRunning` flag stays false for the whole window
     * between a process restart and the system rebinding the service, which
     * made the app claim the feature was off while the user had it on. Ask the
     * framework first, read the raw secure setting for OEMs that report an
     * empty service list, and keep the flag only as a last resort.
     */
    fun isMediaKeyServiceEnabled(): Boolean {
        val component = ComponentName(activity, MediaKeyAccessibilityService::class.java)

        val known = runCatching {
            val manager =
                activity.getSystemService(Context.ACCESSIBILITY_SERVICE) as AccessibilityManager
            manager
                .getEnabledAccessibilityServiceList(AccessibilityServiceInfo.FEEDBACK_ALL_MASK)
                .any {
                    val info = it?.resolveInfo?.serviceInfo
                    info != null &&
                        info.packageName == component.packageName &&
                        info.name == component.className
                }
        }.getOrDefault(false)
        if (known) return true

        val configured = runCatching {
            Settings.Secure
                .getString(activity.contentResolver, Settings.Secure.ENABLED_ACCESSIBILITY_SERVICES)
                .orEmpty()
                .split(':')
                .any {
                    it.equals(component.flattenToString(), ignoreCase = true) ||
                        it.equals(component.flattenToShortString(), ignoreCase = true)
                }
        }.getOrDefault(false)
        if (configured) return true

        return MediaKeyAccessibilityService.isServiceRunning
    }

    /**
     * Opens the system's "Battery optimization" page. We prefer the
     * REQUEST_IGNORE_BATTERY_OPTIMIZATIONS direct prompt because it lets the
     * user grant the exemption with one tap. The intents are started
     * directly (no resolveActivity, which would need a matching <queries>
     * entry on 11+); a build that has no such screen (e.g. some Huawei
     * builds) throws ActivityNotFoundException and we fall back to the
     * generic list, then to the app details page.
     */
    fun openBatteryOptimizationSettings(): Boolean {
        val direct = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
            data = Uri.parse("package:$packageName")
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        if (tryStart(direct)) return true
        val list = Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        if (tryStart(list)) return true
        return openAppDetails()
    }

    fun openAppDetails(): Boolean {
        return runCatching {
            val intent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
                data = Uri.parse("package:$packageName")
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            activity.startActivity(intent)
            true
        }.getOrDefault(false)
    }

    private fun tryStart(intent: Intent): Boolean {
        return try {
            activity.startActivity(intent)
            true
        } catch (e: ActivityNotFoundException) {
            false
        } catch (e: SecurityException) {
            false
        } catch (e: Exception) {
            false
        }
    }
}
