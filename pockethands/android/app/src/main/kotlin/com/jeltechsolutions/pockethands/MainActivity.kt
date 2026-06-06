package com.jeltechsolutions.pockethands

import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.annotation.NonNull
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * GoCode — Build & Install APK (Replit-style on-device install) Sub-PRD, T-IA5.
 *
 * The native install layer for the server-built release APK. Exposes the
 * `gocode/apk_install` MethodChannel (PRD §3.4) so the Dart-side `ApkInstaller`
 * service can:
 *   - `canInstall`               → is REQUEST_INSTALL_PACKAGES granted (API 26+)?
 *   - `requestInstallPermission` → open the OS "allow this source" settings page.
 *   - `installApk`               → fire the package-installer intent for an APK
 *                                  the app already downloaded into its files dir,
 *                                  handed to the OS via the FileProvider so the
 *                                  installer can read it (API 24+ blocks file://).
 *   - `isInstalled`              → is a package present (Install↔Open decision)?
 *   - `getInstalledVersion`      → installed versionName/versionCode, or null.
 *   - `openApp`                  → launch an already-installed package.
 *
 * Honest caveat (PRD §7): GoCode can never *silently* install — the OS always
 * shows its own per-install confirmation, and the user grants "allow GoCode to
 * install apps" once. These methods drive that flow; they do not bypass it.
 */
class MainActivity : FlutterActivity() {
    companion object {
        /** Matches the Dart side (`ApkInstaller`) and the §3.4 spec. */
        private const val CHANNEL = "gocode/apk_install"

        /** Must match the `<provider>` authority in AndroidManifest.xml. */
        private const val FILE_PROVIDER_AUTHORITY =
            "com.jeltechsolutions.pockethands.fileprovider"

        private const val APK_MIME = "application/vnd.android.package-archive"
    }

    override fun configureFlutterEngine(@NonNull flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            CHANNEL,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "canInstall" -> result.success(canInstall())
                "requestInstallPermission" -> {
                    requestInstallPermission()
                    result.success(null)
                }
                "installApk" -> {
                    val path = call.argument<String>("path")
                    if (path.isNullOrEmpty()) {
                        result.error(
                            "invalid_args",
                            "installApk requires a non-empty 'path'",
                            null,
                        )
                    } else {
                        installApk(path, result)
                    }
                }
                "isInstalled" -> {
                    val packageId = call.argument<String>("packageId")
                    if (packageId.isNullOrEmpty()) {
                        result.error(
                            "invalid_args",
                            "isInstalled requires a non-empty 'packageId'",
                            null,
                        )
                    } else {
                        result.success(isInstalled(packageId))
                    }
                }
                "getInstalledVersion" -> {
                    val packageId = call.argument<String>("packageId")
                    if (packageId.isNullOrEmpty()) {
                        result.error(
                            "invalid_args",
                            "getInstalledVersion requires a non-empty 'packageId'",
                            null,
                        )
                    } else {
                        result.success(getInstalledVersion(packageId))
                    }
                }
                "openApp" -> {
                    val packageId = call.argument<String>("packageId")
                    if (packageId.isNullOrEmpty()) {
                        result.error(
                            "invalid_args",
                            "openApp requires a non-empty 'packageId'",
                            null,
                        )
                    } else {
                        result.success(openApp(packageId))
                    }
                }
                else -> result.notImplemented()
            }
        }
    }

    /**
     * Whether this app may request package installs. Pre-API-26 the install
     * intent is gated by the legacy "Unknown sources" toggle (no per-app API),
     * so we report `true` and let the OS dialog handle it.
     */
    private fun canInstall(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            packageManager.canRequestPackageInstalls()
        } else {
            true
        }
    }

    /**
     * Open the per-app "allow this source to install apps" settings page (API
     * 26+). On older devices there is no per-app screen, so we fall back to the
     * global Security settings. The result of the grant is observed later via
     * [canInstall] when the user returns.
     */
    private fun requestInstallPermission() {
        val intent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Intent(
                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                Uri.parse("package:$packageName"),
            )
        } else {
            Intent(Settings.ACTION_SECURITY_SETTINGS)
        }
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        startActivity(intent)
    }

    /**
     * Hand the downloaded APK at [path] to the system package installer. The
     * file MUST live in the app's files dir (exposed by file_paths.xml); we
     * grant the installer temporary read access via the FileProvider content
     * URI + [Intent.FLAG_GRANT_READ_URI_PERMISSION]. The OS then shows its own
     * install confirmation — we cannot and do not bypass it.
     */
    private fun installApk(path: String, result: MethodChannel.Result) {
        val file = File(path)
        if (!file.exists()) {
            result.error("not_found", "APK file does not exist: $path", null)
            return
        }
        try {
            val apkUri: Uri = FileProvider.getUriForFile(
                this,
                FILE_PROVIDER_AUTHORITY,
                file,
            )
            val intent = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(apkUri, APK_MIME)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(intent)
            // We cannot observe the OS install result synchronously (the
            // installer is a separate activity); success here means "the OS
            // installer was launched". The Dart side confirms the real outcome
            // afterward via isInstalled(packageId).
            result.success(true)
        } catch (e: Exception) {
            result.error("install_failed", e.message, null)
        }
    }

    private fun isInstalled(packageId: String): Boolean {
        return try {
            packageManager.getPackageInfo(packageId, 0)
            true
        } catch (e: PackageManager.NameNotFoundException) {
            false
        }
    }

    /**
     * Returns `{versionName, versionCode}` for an installed package, or `null`
     * if it isn't installed. `versionCode` is returned as a [Long] so the
     * API-28+ `longVersionCode` range survives (Dart sees it as an int).
     */
    private fun getInstalledVersion(packageId: String): Map<String, Any?>? {
        return try {
            val info = packageManager.getPackageInfo(packageId, 0)
            val code: Long = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                info.longVersionCode
            } else {
                @Suppress("DEPRECATION")
                info.versionCode.toLong()
            }
            mapOf(
                "versionName" to info.versionName,
                "versionCode" to code,
            )
        } catch (e: PackageManager.NameNotFoundException) {
            null
        }
    }

    /**
     * Launch an installed package's main activity. Returns `true` if a launch
     * intent existed and was fired, `false` if the package has no launcher
     * entry (or isn't installed).
     */
    private fun openApp(packageId: String): Boolean {
        val launch = packageManager.getLaunchIntentForPackage(packageId)
            ?: return false
        launch.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        startActivity(launch)
        return true
    }
}
