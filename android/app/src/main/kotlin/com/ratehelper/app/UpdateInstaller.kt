package com.ratehelper.app

import android.app.Activity
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageManager
import android.content.pm.Signature
import android.os.Build
import androidx.core.content.FileProvider
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.MessageDigest

/**
 * In-app update: `canInstallPackages`, `inspectUpdateApk`, `installApk`.
 *
 * Archive parsing reads the whole APK, so inspect/install run on [io]; only
 * the installer hand-off (startActivity) happens back on the main thread.
 */
internal class UpdateInstaller(
    private val activity: Activity,
    private val io: BackgroundIo,
) {

    companion object {
        /** Must match `res/xml/file_provider_paths.xml` and the Dart updater. */
        private const val UPDATE_APK_DIR = "updates"
        private const val APK_MIME_TYPE = "application/vnd.android.package-archive"

        /** Split-per-ABI builds add `abi * 1000` to the base versionCode. */
        private const val ABI_VERSION_CODE_STEP = 1000L

        fun versionCodeOf(info: PackageInfo): Long {
            return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                info.longVersionCode
            } else {
                @Suppress("DEPRECATION")
                info.versionCode.toLong()
            }
        }
    }

    private val packageManager: PackageManager get() = activity.packageManager
    private val packageName: String get() = activity.packageName

    /**
     * Whether the user has granted "install unknown apps" to RateHelper.
     * Without it the installer intent opens a dead end, so the update dialog
     * asks for the permission first instead of looking broken.
     */
    fun canInstallPackages(): Boolean = runCatching {
        packageManager.canRequestPackageInstalls()
    }.getOrDefault(false)

    /**
     * Package name, versionCode, and signing-cert SHA-256 of a cache APK,
     * plus the same facts for the app that is running. Dart compares them
     * before it asks to launch the installer. Null when the file is outside
     * the cache dir or the archive cannot be read.
     *
     * Keep the comparison in lockstep with `decideApkInstall`.
     */
    fun inspectUpdateApk(path: String?, result: MethodChannel.Result) {
        io.execute(result, cancelValue = null, failureValue = null) {
            inspectUpdateApkBlocking(path)
        }
    }

    /**
     * Opens the system installer only when the archive is this app, signed
     * by the same certificate, and has a higher versionCode.
     *
     * Replies `launched`, `signature`, `package`, `version`, `abi_mismatch`,
     * or `rejected`. A mismatch deletes the file and does not call
     * startActivity. Paths are not logged.
     */
    fun installApk(path: String?, result: MethodChannel.Result) {
        io.executeThen(
            result,
            cancelValue = "rejected",
            failureValue = "rejected",
            work = { checkUpdateApkBlocking(path) },
        ) { checked ->
            val file = checked.first
            val code = checked.second
            if (file == null || code != "ok") code else launchInstaller(file)
        }
    }

    private fun inspectUpdateApkBlocking(path: String?): Map<String, Any>? {
        val file = allowedUpdateFile(path) ?: return null
        val facts = readUpdateApkFacts(file) ?: return null
        if (facts.archiveVersionCode > Int.MAX_VALUE) return null
        if (facts.installedVersionCode > Int.MAX_VALUE) return null
        return mapOf(
            "archivePackage" to facts.archivePackage,
            "archiveVersionCode" to facts.archiveVersionCode.toInt(),
            "archiveCertSha256" to facts.archiveCertSha256,
            "installedPackage" to packageName,
            "installedVersionCode" to facts.installedVersionCode.toInt(),
            "installedCertSha256" to facts.installedCertSha256,
        )
    }

    /**
     * Background half of [installApk]: the file plus `ok`, or a null file
     * plus the failure code (the file is already deleted then).
     */
    private fun checkUpdateApkBlocking(path: String?): Pair<File?, String> {
        val file = allowedUpdateFile(path) ?: return Pair(null, "rejected")
        val facts = readUpdateApkFacts(file)
        if (facts == null) {
            file.delete()
            return Pair(null, "rejected")
        }
        val code = trustCode(facts)
        if (code != "ok") {
            file.delete()
            return Pair(null, code)
        }
        return Pair(file, "ok")
    }

    /** Main thread. */
    private fun launchInstaller(file: File): String {
        return runCatching {
            val uri = FileProvider.getUriForFile(
                activity,
                "$packageName.fileprovider",
                file
            )
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, APK_MIME_TYPE)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            activity.startActivity(intent)
            "launched"
        }.getOrElse {
            file.delete()
            "rejected"
        }
    }

    private fun trustCode(facts: UpdateApkFacts): String {
        if (facts.archivePackage != packageName) return "package"
        if (!facts.archiveCertSha256.equals(facts.installedCertSha256, ignoreCase = true)) {
            return "signature"
        }
        if (facts.archiveVersionCode <= facts.installedVersionCode) {
            return if (isAbiOffsetMismatch(facts.archiveVersionCode, facts.installedVersionCode)) {
                "abi_mismatch"
            } else {
                "version"
            }
        }
        return "ok"
    }

    /**
     * A newer base version that only looks older because the installed APK
     * carries a larger split-per-ABI offset (e.g. installed arm64 `2005`,
     * candidate universal `6`). Still refused, but with its own reason so
     * the updater can pick the matching per-ABI APK instead.
     */
    private fun isAbiOffsetMismatch(archive: Long, installed: Long): Boolean {
        val archiveBase = archive % ABI_VERSION_CODE_STEP
        val installedBase = installed % ABI_VERSION_CODE_STEP
        val archiveAbi = archive / ABI_VERSION_CODE_STEP
        val installedAbi = installed / ABI_VERSION_CODE_STEP
        return archiveBase > installedBase && archiveAbi != installedAbi
    }

    private fun allowedUpdateFile(path: String?): File? {
        if (path.isNullOrBlank()) return null
        return runCatching {
            val allowedDir = File(activity.cacheDir, UPDATE_APK_DIR).canonicalFile
            val file = File(path).canonicalFile
            if (!file.path.startsWith(allowedDir.path + File.separator)) return null
            if (!file.isFile || file.length() <= 0L) return null
            file
        }.getOrNull()
    }

    private fun readUpdateApkFacts(file: File): UpdateApkFacts? {
        return runCatching {
            val archive = packageArchiveInfo(file.path) ?: return null
            val installed = installedPackageInfo()
            // Android 9 can hand back an archive without signingInfo. Both
            // sides then use the legacy signature list, so the two sets are
            // still compared like for like; an empty list fails closed.
            val legacy = Build.VERSION.SDK_INT >= Build.VERSION_CODES.P &&
                archive.signingInfo == null
            val archiveCert = signerSha256(archive, legacy) ?: return null
            val installedCert = signerSha256(installed, legacy) ?: return null
            UpdateApkFacts(
                archivePackage = archive.packageName,
                archiveVersionCode = versionCodeOf(archive),
                archiveCertSha256 = archiveCert,
                installedVersionCode = versionCodeOf(installed),
                installedCertSha256 = installedCert,
            )
        }.getOrNull()
    }

    private fun packageArchiveInfo(path: String): PackageInfo? {
        val flags = signingFlags()
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            packageManager.getPackageArchiveInfo(
                path,
                PackageManager.PackageInfoFlags.of(flags.toLong()),
            )
        } else {
            @Suppress("DEPRECATION")
            packageManager.getPackageArchiveInfo(path, flags)
        }
    }

    private fun installedPackageInfo(): PackageInfo {
        val flags = signingFlags()
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            packageManager.getPackageInfo(
                packageName,
                PackageManager.PackageInfoFlags.of(flags.toLong()),
            )
        } else {
            @Suppress("DEPRECATION")
            packageManager.getPackageInfo(packageName, flags)
        }
    }

    /**
     * GET_SIGNING_CERTIFICATES on 9+, plus the legacy GET_SIGNATURES so the
     * fallback in [readUpdateApkFacts] has something to read. On Android 9
     * the archive parser only collects certificates when GET_SIGNATURES is
     * set, which is also why signingInfo can come back null there.
     */
    @Suppress("DEPRECATION")
    private fun signingFlags(): Int {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            PackageManager.GET_SIGNING_CERTIFICATES or PackageManager.GET_SIGNATURES
        } else {
            PackageManager.GET_SIGNATURES
        }
    }

    /** Current signer set, sorted SHA-256 hex, comma-separated. */
    private fun signerSha256(info: PackageInfo, legacy: Boolean): String? {
        val hashes = signerHashes(info, legacy)
        if (hashes.isEmpty()) return null
        return hashes.sorted().joinToString(",")
    }

    private fun signerHashes(info: PackageInfo, legacy: Boolean): List<String> {
        val signatures: List<Signature> =
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P && !legacy) {
                val signing = info.signingInfo ?: return emptyList()
                if (signing.hasMultipleSigners()) {
                    signing.apkContentsSigners?.toList().orEmpty()
                } else {
                    val history = signing.signingCertificateHistory
                    if (history.isNullOrEmpty()) emptyList() else listOf(history.last())
                }
            } else {
                @Suppress("DEPRECATION")
                info.signatures?.toList().orEmpty()
            }
        return signatures.map { sha256Hex(it.toByteArray()) }
    }

    private fun sha256Hex(bytes: ByteArray): String {
        val digest = MessageDigest.getInstance("SHA-256").digest(bytes)
        return digest.joinToString("") { byte -> "%02X".format(byte) }
    }

    private data class UpdateApkFacts(
        val archivePackage: String,
        val archiveVersionCode: Long,
        val archiveCertSha256: String,
        val installedVersionCode: Long,
        val installedCertSha256: String,
    )
}
