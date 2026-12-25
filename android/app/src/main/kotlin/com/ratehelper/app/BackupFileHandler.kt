package com.ratehelper.app

import android.app.Activity
import android.content.Intent
import android.net.Uri
import android.provider.OpenableColumns
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream

/**
 * Backup export (`saveBackupFile`) and import (`pickBackupFile`) through the
 * system document picker. The picker result arrives in
 * [onActivityResult]; the ContentResolver read/write then runs on [io].
 */
internal class BackupFileHandler(
    private val activity: Activity,
    private val io: BackgroundIo,
) {

    companion object {
        const val REQUEST_SAVE_BACKUP = 4713
        const val REQUEST_OPEN_BACKUP = 4714
        private const val MAX_BACKUP_BYTES = 5 * 1024 * 1024
        private val OPEN_CANCELLED = mapOf("status" to "cancelled")
        private val OPEN_FAILED = mapOf("status" to "failed")
    }

    private var pendingSaveBackupResult: MethodChannel.Result? = null
    private var pendingSaveBackupContent: String? = null
    private var pendingOpenBackupResult: MethodChannel.Result? = null

    @Suppress("DEPRECATION")
    fun saveBackupFile(fileName: String?, content: String?, result: MethodChannel.Result) {
        if (fileName.isNullOrBlank() || content == null) {
            result.success("failed")
            return
        }
        pendingSaveBackupResult?.success("cancelled")
        pendingSaveBackupResult = result
        pendingSaveBackupContent = content
        val launched = runCatching {
            val intent = Intent(Intent.ACTION_CREATE_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "application/json"
                putExtra(Intent.EXTRA_TITLE, fileName)
            }
            activity.startActivityForResult(intent, REQUEST_SAVE_BACKUP)
            true
        }.getOrDefault(false)
        if (!launched) {
            pendingSaveBackupResult = null
            pendingSaveBackupContent = null
            result.success("failed")
        }
    }

    @Suppress("DEPRECATION")
    fun pickBackupFile(result: MethodChannel.Result) {
        pendingOpenBackupResult?.success(OPEN_CANCELLED)
        pendingOpenBackupResult = result
        val launched = runCatching {
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT).apply {
                addCategory(Intent.CATEGORY_OPENABLE)
                type = "*/*"
                putExtra(
                    Intent.EXTRA_MIME_TYPES,
                    arrayOf("application/json", "text/plain", "application/octet-stream"),
                )
            }
            activity.startActivityForResult(intent, REQUEST_OPEN_BACKUP)
            true
        }.getOrDefault(false)
        if (!launched) {
            pendingOpenBackupResult = null
            result.success(OPEN_FAILED)
        }
    }

    /** True when [requestCode] belonged to this handler. */
    fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?): Boolean {
        when (requestCode) {
            REQUEST_SAVE_BACKUP -> {
                val result = pendingSaveBackupResult ?: return true
                val content = pendingSaveBackupContent
                pendingSaveBackupResult = null
                pendingSaveBackupContent = null
                val uri = data?.data
                if (resultCode != Activity.RESULT_OK || uri == null || content == null) {
                    result.success("cancelled")
                    return true
                }
                io.execute(result, cancelValue = "cancelled", failureValue = "failed") {
                    if (writeBackupUri(uri, content)) "saved" else "failed"
                }
                return true
            }
            REQUEST_OPEN_BACKUP -> {
                val result = pendingOpenBackupResult ?: return true
                pendingOpenBackupResult = null
                val uri = data?.data
                if (resultCode != Activity.RESULT_OK || uri == null) {
                    result.success(OPEN_CANCELLED)
                    return true
                }
                io.execute(result, cancelValue = OPEN_CANCELLED, failureValue = OPEN_FAILED) {
                    readBackupUri(uri)
                }
                return true
            }
        }
        return false
    }

    /** From onDestroy: answers any picker that never came back. */
    fun cancelPending() {
        pendingSaveBackupResult?.let { runCatching { it.success("cancelled") } }
        pendingSaveBackupResult = null
        pendingSaveBackupContent = null
        pendingOpenBackupResult?.let { runCatching { it.success(OPEN_CANCELLED) } }
        pendingOpenBackupResult = null
    }

    /** Background thread. */
    private fun writeBackupUri(uri: Uri, content: String): Boolean {
        val resolver = activity.contentResolver
        return runCatching {
            val stream = runCatching {
                resolver.openOutputStream(uri, "wt")
            }.getOrNull() ?: resolver.openOutputStream(uri)
            if (stream == null) {
                false
            } else {
                stream.use { out ->
                    out.write(content.toByteArray(Charsets.UTF_8))
                    out.flush()
                }
                true
            }
        }.getOrDefault(false)
    }

    /** Background thread. */
    private fun readBackupUri(uri: Uri): Map<String, Any> {
        val resolver = activity.contentResolver
        return runCatching {
            resolver.query(
                uri,
                arrayOf(OpenableColumns.SIZE),
                null,
                null,
                null,
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val idx = cursor.getColumnIndex(OpenableColumns.SIZE)
                    if (idx >= 0 && !cursor.isNull(idx)) {
                        val size = cursor.getLong(idx)
                        if (size > MAX_BACKUP_BYTES) {
                            return mapOf("status" to "too_large")
                        }
                    }
                }
            }
            val input = resolver.openInputStream(uri)
                ?: return OPEN_FAILED
            input.use { stream ->
                val buffer = ByteArrayOutputStream()
                val chunk = ByteArray(16 * 1024)
                var total = 0
                while (true) {
                    val read = stream.read(chunk)
                    if (read <= 0) break
                    total += read
                    if (total > MAX_BACKUP_BYTES) {
                        return mapOf("status" to "too_large")
                    }
                    buffer.write(chunk, 0, read)
                }
                val text = buffer.toByteArray().toString(Charsets.UTF_8)
                mapOf("status" to "ok", "content" to text)
            }
        }.getOrElse {
            OPEN_FAILED
        }
    }
}
