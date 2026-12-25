package com.ratehelper.app

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * `pickBugScreenshot`: lets the driver attach one PNG/JPEG to a bug report.
 * The picked image is copied into the cache on [io] and Dart gets the path.
 */
internal class ScreenshotPicker(
    private val activity: Activity,
    private val io: BackgroundIo,
) {

    companion object {
        const val REQUEST_PICK_SCREENSHOT = 4715
        private const val MAX_SCREENSHOT_BYTES = 5 * 1024 * 1024
        private const val BUG_SCREENSHOT_DIR = "bug_reports"
        private val CANCELLED = mapOf("status" to "cancelled")
        private val FAILED = mapOf("status" to "failed")
    }

    private var pendingPickScreenshotResult: MethodChannel.Result? = null

    @Suppress("DEPRECATION")
    fun pickBugScreenshot(result: MethodChannel.Result) {
        pendingPickScreenshotResult?.success(CANCELLED)
        pendingPickScreenshotResult = result
        val launched = runCatching {
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "image/*"
                putExtra(
                    Intent.EXTRA_MIME_TYPES,
                    arrayOf("image/png", "image/jpeg"),
                )
            }
            activity.startActivityForResult(intent, REQUEST_PICK_SCREENSHOT)
            true
        }.getOrDefault(false)
        if (!launched) {
            pendingPickScreenshotResult = null
            result.success(FAILED)
        }
    }

    /** True when [requestCode] belonged to this handler. */
    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        if (requestCode != REQUEST_PICK_SCREENSHOT) return false
        val result = pendingPickScreenshotResult ?: return true
        pendingPickScreenshotResult = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            result.success(CANCELLED)
            return true
        }
        io.execute(result, cancelValue = CANCELLED, failureValue = FAILED) {
            copyScreenshotUriToCache(uri)
        }
        return true
    }

    /** From onDestroy: answers a picker that never came back. */
    fun cancelPending() {
        pendingPickScreenshotResult?.let { runCatching { it.success(CANCELLED) } }
        pendingPickScreenshotResult = null
    }

    /** Background thread. */
    private fun copyScreenshotUriToCache(uri: Uri): Map<String, Any> {
        val resolver = activity.contentResolver
        return runCatching {
            val mimeType = resolver.getType(uri)?.lowercase()
                ?: return FAILED
            if (mimeType !in setOf("image/png", "image/jpeg", "image/jpg")) {
                return FAILED
            }
            var displayName = "screenshot.png"
            resolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE),
                null,
                null,
                null,
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val sizeIdx = cursor.getColumnIndex(OpenableColumns.SIZE)
                    if (sizeIdx >= 0 && !cursor.isNull(sizeIdx)) {
                        val size = cursor.getLong(sizeIdx)
                        if (size > MAX_SCREENSHOT_BYTES) {
                            return mapOf("status" to "too_large")
                        }
                    }
                    val nameIdx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (nameIdx >= 0 && !cursor.isNull(nameIdx)) {
                        val rawName = cursor.getString(nameIdx)?.trim().orEmpty()
                        if (rawName.isNotEmpty()) {
                            displayName = rawName.replace(Regex("[^a-zA-Z0-9._-]"), "_")
                        }
                    }
                }
            }
            val ext = when (mimeType) {
                "image/jpeg", "image/jpg" -> "jpg"
                else -> "png"
            }
            val dir = File(activity.cacheDir, BUG_SCREENSHOT_DIR).apply { mkdirs() }
            dir.listFiles()?.forEach { runCatching { it.delete() } }
            val outFile = File(dir, "bug_screenshot.$ext")
            val input = resolver.openInputStream(uri)
                ?: return FAILED
            input.use { stream ->
                outFile.outputStream().use { out ->
                    val chunk = ByteArray(16 * 1024)
                    var total = 0
                    while (true) {
                        val read = stream.read(chunk)
                        if (read <= 0) break
                        total += read
                        if (total > MAX_SCREENSHOT_BYTES) {
                            runCatching { outFile.delete() }
                            return mapOf("status" to "too_large")
                        }
                        out.write(chunk, 0, read)
                    }
                    out.flush()
                }
            }
            mapOf(
                "status" to "ok",
                "path" to outFile.absolutePath,
                "name" to displayName,
                "mimeType" to mimeType,
            )
        }.getOrElse {
            FAILED
        }
    }
}
