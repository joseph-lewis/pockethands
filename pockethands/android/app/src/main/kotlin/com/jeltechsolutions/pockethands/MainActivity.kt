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

        /**
         * Post-Install Runtime-Crash Self-Heal Sub-PRD, T-RC2.
         *
         * Default launch-watch window (PRD §3.2 / §9): long enough for a cold
         * start + a launch crash, short enough not to leave a `logcat` reader
         * running. Tunable per-call via the `windowMs` arg from Dart.
         */
        private const val DEFAULT_CRASH_WINDOW_MS = 8000L

        /** Max stack frames retained per crash (bounded for privacy — PRD §5). */
        private const val MAX_CRASH_FRAMES = 14

        /** Max raw `logcat` lines kept as the captured fatal tail. */
        private const val MAX_CRASH_TAIL_LINES = 80
    }

    // ------------------------------------------------------------------
    // Post-Install Runtime-Crash watch (T-RC2). A scoped `logcat` reader
    // armed BEFORE launch (so a <200ms launch crash is not missed), parsing
    // the FIRST fatal block attributable to the target package (first-fatal-
    // wins), self-stopping at the window end. Mirrors the pure Dart parser in
    // lib/features/apk_install/apk_crash.dart so getLastCrash() returns a map
    // matching ApkCrashReport. Graceful `unavailable` (never a false "no
    // crash") when the OS denies log access. PRD §3.1–§3.3.
    // ------------------------------------------------------------------

    private val crashLock = Any()

    @Volatile
    private var lastCrash: Map<String, Any?>? = null

    @Volatile
    private var crashStop: Boolean = false

    @Volatile
    private var crashProc: Process? = null

    private var crashThread: Thread? = null
    private var crashWatchdog: Thread? = null

    // Parser regexes — kept in lockstep with apk_crash.dart's pure parser.
    private val ttPrefixRe =
        Regex("^\\d{2}-\\d{2}\\s+\\d{2}:\\d{2}:\\d{2}\\.\\d+\\s+(\\d+)\\s+\\d+\\s+[VDIWEFA]\\s+[^:]*:\\s?(.*)$")
    private val processLineRe =
        Regex("Process:\\s*([A-Za-z0-9_.]+),\\s*PID:\\s*(\\d+)")
    private val throwableRe =
        Regex("^(Caused by:\\s*)?([A-Za-z_$][A-Za-z0-9_$.]*(?:Exception|Error|Throwable))")
    private val fatalSignalRe = Regex("Fatal signal\\s+(\\d+)\\s*\\(([A-Z]+)\\)")
    private val anrRe = Regex("^ANR in\\s+([A-Za-z0-9_.]+)")
    private val fileLineRe = Regex("([A-Za-z0-9_]+\\.(?:kt|java|dart)):(\\d+)")
    private val angleAttrRe = Regex(">>>\\s*([A-Za-z0-9_.]+)\\s*<<<")
    private val pidInBodyRe = Regex("\\bpid:\\s*(\\d+)")
    private val anrPidRe = Regex("^PID:\\s*(\\d+)")
    private val anrReasonRe = Regex("^Reason:\\s*(.+)$")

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
                "startCrashWatch" -> {
                    val packageId = call.argument<String>("packageId")
                    if (packageId.isNullOrEmpty()) {
                        result.error(
                            "invalid_args",
                            "startCrashWatch requires a non-empty 'packageId'",
                            null,
                        )
                    } else {
                        val windowMs =
                            call.argument<Number>("windowMs")?.toLong()
                                ?: DEFAULT_CRASH_WINDOW_MS
                        startCrashWatch(packageId, windowMs)
                        result.success(null)
                    }
                }
                "stopCrashWatch" -> {
                    stopCrashWatch()
                    result.success(null)
                }
                "getLastCrash" -> result.success(getLastCrash())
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

    /**
     * Arm a scoped `logcat` reader for [packageId] for [windowMs] (PRD §3.2).
     *
     * Arm-before-launch contract: the `logcat` child process is spawned
     * SYNCHRONOUSLY here (before this method returns) so a subsequent
     * `openApp(packageId)` from Dart cannot outrun the reader and miss an
     * immediate launch crash. We `logcat -c` first so only post-arm log lines
     * are considered (no stale crash from a previous run). The blocking read
     * loop runs on a daemon thread; a watchdog enforces the window end even if
     * the log is silent. On a denied/locked-down device the spawn throws and we
     * record `unavailable` — never a false "no crash".
     */
    private fun startCrashWatch(packageId: String, windowMs: Long) {
        stopCrashWatch()
        synchronized(crashLock) { lastCrash = null }
        crashStop = false

        val proc: Process = try {
            // Best-effort clear so we only observe crashes that happen AFTER we
            // arm (i.e. for the launch we are about to trigger). Failure here is
            // non-fatal — we just may also see pre-arm lines, which the
            // attribution + first-fatal-wins logic still filters correctly.
            try {
                ProcessBuilder("logcat", "-c").start().waitFor()
            } catch (_: Exception) {
                // ignore — clearing is an optimisation, not a requirement
            }
            ProcessBuilder("logcat", "-v", "threadtime", "-b", "main", "-b", "crash")
                .redirectErrorStream(true)
                .start()
        } catch (e: Exception) {
            // Log access denied / spawn failed → graceful unavailable, NOT a
            // false "no crash" (PRD §3.1 graceful degrade).
            synchronized(crashLock) {
                lastCrash = unavailableMap(packageId, "logcat unavailable: ${e.message}")
            }
            return
        }

        crashProc = proc
        val deadline = System.currentTimeMillis() + windowMs

        val reader = Thread { runCrashReader(proc, packageId, deadline) }
        reader.isDaemon = true
        crashThread = reader
        reader.start()

        // Watchdog: readLine() blocks on a silent log, so the in-loop deadline
        // check may never fire. After the window we force-stop by destroying the
        // process, which unblocks the reader (EOF) and lets it finalize.
        val watchdog = Thread {
            try {
                Thread.sleep(windowMs + 500)
            } catch (_: InterruptedException) {
                return@Thread
            }
            crashStop = true
            try {
                proc.destroy()
            } catch (_: Exception) {
                // already gone
            }
        }
        watchdog.isDaemon = true
        crashWatchdog = watchdog
        watchdog.start()
    }

    /** Stop the reader + watchdog and tear down the `logcat` process. Idempotent. */
    private fun stopCrashWatch() {
        crashStop = true
        try {
            crashProc?.destroy()
        } catch (_: Exception) {
            // already gone
        }
        crashWatchdog?.interrupt()
        crashThread?.interrupt()
        crashProc = null
        crashThread = null
        crashWatchdog = null
    }

    /**
     * The latest crash report as a map matching [ApkCrashReport] (Dart), or
     * `null` while the window is still open / nothing has been armed. Terminal
     * states are always one of `detected` / `none` / `unavailable`.
     */
    private fun getLastCrash(): Map<String, Any?>? = synchronized(crashLock) { lastCrash }

    /**
     * Stream the scoped `logcat`, detect the first attributable fatal block, and
     * set [lastCrash]. On window end / EOF with no attributable fatal, record a
     * `none` report (the app is fine — no false alarm).
     */
    private fun runCrashReader(proc: Process, packageId: String, deadline: Long) {
        val rawLines = ArrayList<String>()
        val payloads = ArrayList<String>()
        val pids = ArrayList<Int?>()
        var pendingStart = -1
        var linesAfterPending = 0

        try {
            val reader = proc.inputStream.bufferedReader()
            while (!crashStop && System.currentTimeMillis() < deadline) {
                val line = reader.readLine() ?: break
                val stripped = stripLine(line)
                rawLines.add(line)
                payloads.add(stripped.second)
                pids.add(stripped.first)
                val idx = payloads.size - 1
                val pt = stripped.second.trim()
                val isMarker = pt.startsWith("FATAL EXCEPTION") ||
                    pt.contains("Fatal signal") ||
                    anrRe.containsMatchIn(pt)

                if (pendingStart >= 0) {
                    linesAfterPending++
                    // A pending block is fully captured once we've read enough
                    // trailing lines or hit the next fatal marker; parse it now.
                    if (linesAfterPending >= 60 || (isMarker && idx != pendingStart)) {
                        val rep = parseBlock(rawLines, payloads, pids, pendingStart, packageId)
                        if (rep != null) {
                            synchronized(crashLock) { lastCrash = rep }
                            return
                        }
                        pendingStart = -1
                        linesAfterPending = 0
                    }
                }
                if (pendingStart < 0 && isMarker) {
                    pendingStart = idx
                    linesAfterPending = 0
                }
            }
            // Window ended / EOF: finalize a still-pending block.
            if (pendingStart >= 0) {
                val rep = parseBlock(rawLines, payloads, pids, pendingStart, packageId)
                if (rep != null) {
                    synchronized(crashLock) { lastCrash = rep }
                    return
                }
            }
        } catch (_: Exception) {
            // Reader closed/interrupted by stopCrashWatch → fall through to the
            // terminal "none" state below.
        } finally {
            try {
                proc.destroy()
            } catch (_: Exception) {
                // already gone
            }
        }
        synchronized(crashLock) {
            if (lastCrash == null) lastCrash = noneMap(packageId)
        }
    }

    /** Strip a threadtime `logcat` line to `(pid, payload)`; raw line if unmatched. */
    private fun stripLine(line: String): Pair<Int?, String> {
        val m = ttPrefixRe.find(line)
        return if (m != null) {
            Pair(m.groupValues[1].toIntOrNull(), m.groupValues[2])
        } else {
            Pair(null, line)
        }
    }

    /** Dispatch a fatal block at [start] to the right parser. Null = not ours. */
    private fun parseBlock(
        rawLines: List<String>,
        payloads: List<String>,
        pids: List<Int?>,
        start: Int,
        packageId: String,
    ): Map<String, Any?>? {
        val p0 = payloads[start].trimEnd()
        return when {
            p0.startsWith("FATAL EXCEPTION") ->
                parseJavaFatal(rawLines, payloads, start, packageId)
            p0.contains("Fatal signal") ->
                parseNativeSignal(rawLines, payloads, pids, start, packageId)
            anrRe.containsMatchIn(p0.trimStart()) ->
                parseAnr(rawLines, payloads, start, packageId)
            else -> null
        }
    }

    private fun parseJavaFatal(
        rawLines: List<String>,
        payloads: List<String>,
        start: Int,
        packageId: String,
    ): Map<String, Any?>? {
        val end = minOf(start + 60, payloads.size)
        var pid: Int? = null
        var attributed = false
        var exceptionClass: String? = null
        val frames = ArrayList<String>()

        for (i in start until end) {
            val p = payloads[i].trim()
            val proc = processLineRe.find(p)
            if (proc != null) {
                if (proc.groupValues[1] == packageId) {
                    attributed = true
                    pid = proc.groupValues[2].toIntOrNull()
                } else {
                    // FATAL block for a different package — not attributable.
                    return null
                }
                continue
            }
            if (exceptionClass == null && !p.startsWith("at ")) {
                val thr = throwableRe.find(p)
                if (thr != null) exceptionClass = thr.groupValues[2]
            }
            if (p.startsWith("at ") && frames.size < MAX_CRASH_FRAMES) frames.add(p)
        }

        if (!attributed || exceptionClass == null) return null
        return detectedMap(
            packageId,
            "fatalException",
            exceptionClass,
            frames,
            firstFileLine(frames, packageId),
            pid,
            tail(rawLines, start),
        )
    }

    private fun parseNativeSignal(
        rawLines: List<String>,
        payloads: List<String>,
        pids: List<Int?>,
        start: Int,
        packageId: String,
    ): Map<String, Any?>? {
        val end = minOf(start + 60, payloads.size)
        val sig = fatalSignalRe.find(payloads[start]) ?: return null
        var attributed = false
        var pid: Int? = pids[start]
        val frames = ArrayList<String>()

        for (i in start until end) {
            val p = payloads[i].trim()
            if (!attributed) {
                val angle = angleAttrRe.find(p)
                if (angle != null && angle.groupValues[1] == packageId) {
                    attributed = true
                } else if (p.contains("($packageId)") || p.contains(" $packageId ")) {
                    attributed = true
                }
            }
            val pidMatch = pidInBodyRe.find(p)
            if (pidMatch != null) pid = pidMatch.groupValues[1].toIntOrNull()
            if (p.startsWith("#") && frames.size < MAX_CRASH_FRAMES) frames.add(p)
        }

        if (!attributed) return null
        val signal = "signal ${sig.groupValues[1]} (${sig.groupValues[2]})"
        return detectedMap(
            packageId,
            "nativeSignal",
            signal,
            frames,
            firstFileLine(frames, packageId),
            pid,
            tail(rawLines, start),
        )
    }

    private fun parseAnr(
        rawLines: List<String>,
        payloads: List<String>,
        start: Int,
        packageId: String,
    ): Map<String, Any?>? {
        val anr = anrRe.find(payloads[start].trim()) ?: return null
        if (anr.groupValues[1] != packageId) return null

        val end = minOf(start + 20, payloads.size)
        var pid: Int? = null
        var reason: String? = null
        for (i in start until end) {
            val p = payloads[i].trim()
            val pidMatch = anrPidRe.find(p)
            if (pidMatch != null) pid = pidMatch.groupValues[1].toIntOrNull()
            val reasonMatch = anrReasonRe.find(p)
            if (reasonMatch != null && reason == null) reason = reasonMatch.groupValues[1].trim()
        }

        val exceptionClass = if (!reason.isNullOrEmpty()) "ANR: $reason" else "ANR"
        return detectedMap(
            packageId,
            "anr",
            exceptionClass,
            emptyList(),
            null,
            pid,
            tail(rawLines, start),
        )
    }

    /** First frame resolving to the target's own `file.ext:line` (PRD §3.3). */
    private fun firstFileLine(frames: List<String>, packageId: String): String? {
        var fallback: String? = null
        for (frame in frames) {
            val m = fileLineRe.find(frame) ?: continue
            val fileLine = "${m.groupValues[1]}:${m.groupValues[2]}"
            val isProject = frame.contains(packageId) ||
                frame.contains("package:") ||
                frame.contains(".dart")
            if (isProject) return fileLine
            if (fallback == null) fallback = fileLine
        }
        return fallback
    }

    /** A bounded raw-line tail of the fatal block, starting at the anchor. */
    private fun tail(rawLines: List<String>, start: Int): String {
        val end = minOf(start + MAX_CRASH_TAIL_LINES, rawLines.size)
        return rawLines.subList(start, end).joinToString("\n").trim()
    }

    private fun detectedMap(
        packageId: String,
        crashKind: String,
        exceptionClass: String?,
        topFrames: List<String>,
        fileLine: String?,
        pid: Int?,
        logTail: String,
    ): Map<String, Any?> = mapOf(
        "packageId" to packageId,
        "availability" to "detected",
        "capturedAt" to System.currentTimeMillis(),
        "crashKind" to crashKind,
        "exceptionClass" to exceptionClass,
        "topFrames" to topFrames,
        "fileLine" to fileLine,
        "logTail" to logTail,
        "pid" to pid,
    )

    private fun noneMap(packageId: String): Map<String, Any?> = mapOf(
        "packageId" to packageId,
        "availability" to "none",
        "capturedAt" to System.currentTimeMillis(),
        "crashKind" to null,
        "exceptionClass" to null,
        "topFrames" to emptyList<String>(),
        "fileLine" to null,
        "logTail" to "",
        "pid" to null,
    )

    private fun unavailableMap(packageId: String, logTail: String): Map<String, Any?> = mapOf(
        "packageId" to packageId,
        "availability" to "unavailable",
        "capturedAt" to System.currentTimeMillis(),
        "crashKind" to null,
        "exceptionClass" to null,
        "topFrames" to emptyList<String>(),
        "fileLine" to null,
        "logTail" to logTail,
        "pid" to null,
    )
}
