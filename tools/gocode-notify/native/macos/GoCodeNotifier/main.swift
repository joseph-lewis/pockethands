// GoCodeNotifier — a tiny Developer-ID-signed macOS app bundle that does the ONE
// thing a `osacompile` applet / `osascript` / `npx` CLI can NOT do: pop the real
// native macOS "“GoCode” Would Like to Send You Notifications · Allow / Don't
// Allow" authorization modal, and post first-class UserNotifications banners that
// the OS attributes to a properly-authorized, signed app.
//
// WHY THIS EXISTS (the honest constraint the zero-dep path could not clear):
//   macOS only shows the native Allow/Deny authorization prompt in response to
//   `UNUserNotificationCenter.requestAuthorization(...)`, and only honours that
//   call from a Developer-ID-signed `.app` bundle with a stable bundle id. An
//   `osacompile` applet is at best ad-hoc signed, so `requestAuthorization`
//   silently no-ops (the dialog never appears) and, on macOS 15/26, its banners
//   are dropped entirely. Shipping a PRE-SIGNED `.app` inside the npm tarball is
//   the supported way to get a real signed notifier through `npx` without asking
//   the user to compile anything (they have no Xcode / Developer ID).
//
// USAGE (argv):
//   GoCodeNotifier request-permission [--timeout 20]
//       → ensures the app is registered, calls requestAuthorization (pops the
//         native Allow dialog the FIRST time), prints one JSON line describing
//         the resulting authorization status, exits 0 on a granted/known status.
//   GoCodeNotifier notify --title T --body B [--sound 0|1] [--id ID]
//                         [--click-app "Cursor"] [--click-path "/abs/proj"]
//       → posts ONE banner via UNUserNotificationCenter. If not yet authorized
//         it requests authorization first (best-effort) so a banner from a fresh
//         install still nudges the user. Click handling re-opens the IDE/project.
//   GoCodeNotifier status   → print the current authorization status as JSON.
//
// CONTRACT: never hangs forever (every path has a hard timeout), always prints a
// single machine-readable JSON status line on stdout, and exits 0 whenever it did
// what it could (the Node side treats a non-zero/ξmissing-binary as "fall back to
// the unsigned applet"). This binary owns NONE of the gating policy — Node decides
// whether to invoke it at all.

import AppKit
import Foundation
import UserNotifications

// MARK: - tiny JSON status line

/// Emit exactly one machine-readable status line the Node wrapper parses, then
/// flush. Keeping the surface to a single line keeps the TS parser trivial and
/// robust to any incidental framework logging on stderr.
///
/// CRITICAL: when this helper is launched via LaunchServices (`open`) — which is
/// MANDATORY for `requestAuthorization` to work — its stdout is NOT connected to
/// the caller's terminal, so the Node wrapper can't read it. So if the caller
/// sets `GOCODE_RESULT_FILE`, we ALSO write the same JSON line there. The Node
/// side reads that file to learn the authorization outcome. We still write stdout
/// for the direct-exec (read-only `status`) path and for manual debugging.
func emit(_ fields: [String: Any]) {
    let data = (try? JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys]))
        ?? Data("{}".utf8)
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write(Data("\n".utf8))
    if let resultPath = ProcessInfo.processInfo.environment["GOCODE_RESULT_FILE"],
       !resultPath.isEmpty {
        var line = data
        line.append(Data("\n".utf8))
        // Best-effort: a failed result-file write must never crash the helper.
        try? line.write(to: URL(fileURLWithPath: resultPath))
    }
}

/// Map a `UNAuthorizationStatus` to a stable string the Node side keys off.
func statusString(_ s: UNAuthorizationStatus) -> String {
    switch s {
    case .notDetermined: return "notDetermined"
    case .denied: return "denied"
    case .authorized: return "authorized"
    case .provisional: return "provisional"
    case .ephemeral: return "ephemeral"
    @unknown default: return "unknown"
    }
}

// MARK: - minimal argv parsing (no third-party deps)

/// Read `--name value` / `--name=value` pairs from argv. A flag with no value is
/// `""` (presence-only). Mirrors the Node CLI's own tiny parser so behaviour is
/// predictable across the two layers.
func parseArgs(_ argv: [String]) -> [String: String] {
    var out: [String: String] = [:]
    var i = 0
    while i < argv.count {
        let a = argv[i]
        if a.hasPrefix("--") {
            if let eq = a.firstIndex(of: "=") {
                let key = String(a[a.index(a.startIndex, offsetBy: 2)..<eq])
                out[key] = String(a[a.index(after: eq)...])
            } else {
                let key = String(a.dropFirst(2))
                let next = (i + 1 < argv.count) ? argv[i + 1] : nil
                if let n = next, !n.hasPrefix("--") {
                    out[key] = n
                    i += 1
                } else {
                    out[key] = ""
                }
            }
        }
        i += 1
    }
    return out
}

// MARK: - notification delegate (foreground display + click routing)

/// The delegate lets the app post a banner while it is itself frontmost-ish (a
/// short-lived CLI run) AND handle a click by opening the IDE/project recorded on
/// the notification's userInfo. The app exits as soon as its work is done.
final class Delegate: NSObject, UNUserNotificationCenterDelegate {
    /// Called back when a delivered notification is CLICKED. We open the IDE/
    /// project recorded in `userInfo` (best-effort) and then terminate.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let info = response.notification.request.content.userInfo
        if let app = info["clickApp"] as? String, !app.isEmpty,
           let proj = info["clickPath"] as? String, !proj.isEmpty {
            let p = Process()
            p.launchPath = "/usr/bin/open"
            p.arguments = ["-a", app, proj]
            try? p.run()
            p.waitUntilExit()
        }
        completionHandler()
        NSApp.terminate(nil)
    }

    /// Foreground-delivery hook — only called in the rare case a notification
    /// fires while THIS helper is still running and frontmost. We normally use
    /// BACKGROUND delivery (post then exit) so the system shows the banner with
    /// default routing; this remains as a harmless fallback that requests the
    /// banner if foreground delivery ever happens.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .list])
    }
}

// MARK: - main

let argv = Array(CommandLine.arguments.dropFirst())
// A click on a delivered banner RELAUNCHES this app bundle with NO arguments
// (LaunchServices re-opens the .app so it can deliver the click to our
// `didReceive` delegate). We must NOT treat that as the default `status` command
// — `status` exits in milliseconds, BEFORE `didReceive` ever fires, so the click
// would do nothing (exactly the "clicking does nothing" bug). So: no args ⇒ the
// special internal `await-click` mode, which keeps the run loop alive briefly so
// the delegate can handle the click (open the IDE/project) and then exits. An
// EXPLICIT `status` call (which always passes the word "status") is unaffected.
let command = argv.first ?? "await-click"
let flags = parseArgs(Array(argv.dropFirst()))

// A hard wall-clock cap so a wedged authorization callback can never hang a hook.
let timeoutSec = Double(flags["timeout"] ?? "") ?? 20.0

/// Slack after `UNUserNotificationCenter.add()`'s completion before the `notify`
/// path exits, so `usernoted` finishes taking ownership of the request (XPC
/// handoff) for BACKGROUND delivery. NOT a wait for on-screen render — `add()`
/// already completed on enqueue. Empirically reliable on macOS 11–26; bump this
/// if a future OS needs more handoff slack. Kept well under `timeoutSec`.
let kPostAddExitDelaySec: Double = 0.15

// UNUserNotificationCenter REQUIRES a bundled app context. We are launched as the
// app bundle's executable, so `UNUserNotificationCenter.current()` is valid. We
// still create an NSApplication so the run loop + notification delivery work.
let app = NSApplication.shared
app.setActivationPolicy(.accessory) // no Dock icon / menu bar — a quiet helper
let delegate = Delegate()
let center = UNUserNotificationCenter.current()
center.delegate = delegate

/// Terminate the process with a final JSON status line. Centralised so every exit
/// path emits exactly one parseable line.
func finish(_ fields: [String: Any], code: Int32 = 0) -> Never {
    emit(fields)
    exit(code)
}

/// Schedule a hard-timeout backstop: if the async work never calls back (OS bug,
/// XPC stall), we still exit with a structured "timeout" line instead of hanging.
func armTimeout(_ note: String) {
    DispatchQueue.global().asyncAfter(deadline: .now() + timeoutSec) {
        finish(["ok": false, "status": "timeout", "detail": note], code: 0)
    }
}

switch command {
case "request-permission":
    armTimeout("requestAuthorization did not return")
    // This is THE call that pops the native Allow/Deny modal the first time. On
    // subsequent runs it resolves immediately with the persisted decision.
    center.requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
        center.getNotificationSettings { settings in
            finish([
                "ok": error == nil,
                "granted": granted,
                "status": statusString(settings.authorizationStatus),
                "detail": error?.localizedDescription ?? "",
            ])
        }
    }

case "status":
    armTimeout("getNotificationSettings did not return")
    center.getNotificationSettings { settings in
        finish([
            "ok": true,
            "status": statusString(settings.authorizationStatus),
        ])
    }

case "notify":
    armTimeout("notification delivery did not return")
    let title = flags["title"] ?? "GoCode"
    let body = flags["body"] ?? ""
    let wantSound = (flags["sound"] ?? "1") != "0"
    let reqId = flags["id"].flatMap { $0.isEmpty ? nil : $0 } ?? UUID().uuidString

    let content = UNMutableNotificationContent()
    content.title = title
    content.body = body
    if wantSound {
        // Prefer the BRAND sound (the same chime the phone push uses) so the
        // computer banner sounds identical to the phone. The file ships in the
        // bundle's Contents/Resources as `gocodechime.caf`; UNNotificationSound
        // resolves a bundled sound BY NAME WITHOUT THE EXTENSION (an Apple
        // requirement — passing "name.caf" fails to resolve and silently falls
        // back to the default). We verify the file is present first and fall
        // back to the system default if it's missing (older bundle / copy fail)
        // so the banner is never silent.
        //
        // NOTE: the resource is named `gocodechime` (not `gocode_notify`)
        // deliberately — macOS caches a FAILED sound-name lookup, so after any
        // build where the sound didn't resolve, the OS will keep playing default
        // for that name until reboot. A fresh resource name sidesteps the stale
        // negative cache.
        let brandSoundBase = "gocodechime"
        if Bundle.main.url(forResource: brandSoundBase, withExtension: "caf") != nil {
            content.sound = UNNotificationSound(named: UNNotificationSoundName(brandSoundBase))
        } else {
            content.sound = .default
        }
    }
    // Carry the optional click target so a click re-opens the IDE/project.
    var userInfo: [String: Any] = [:]
    if let clickApp = flags["click-app"], !clickApp.isEmpty { userInfo["clickApp"] = clickApp }
    if let clickPath = flags["click-path"], !clickPath.isEmpty { userInfo["clickPath"] = clickPath }
    if !userInfo.isEmpty { content.userInfo = userInfo }

    // Post immediately (nil trigger = deliver now). We request authorization
    // first so a banner from a fresh install still surfaces the Allow prompt;
    // if already authorized this resolves instantly without a dialog. We then
    // CHECK the real authorization status before claiming success — a banner
    // "added" while NOT authorized is silently dropped by the OS, so reporting
    // ok:true/posted there would be a lie (and the Node hot path keys its
    // signed-vs-applet choice off a cached "authorized", so a stale-authorized
    // cache after the user revokes permission must be reported honestly).
    // We request FULL authorization ([.alert,.sound,.badge]) — NOT `.provisional`
    // — so on macOS the resulting status is `.authorized` or `.denied`, never
    // `.provisional` (which is a quiet-delivery state that would NOT pop a
    // banner). We still accept `.provisional` defensively below in case a future
    // option set or OS path yields it, but we never opt into it here.
    center.requestAuthorization(options: [.alert, .sound, .badge]) { _, authError in
        center.getNotificationSettings { settings in
            // `.ephemeral` is iOS-only (unavailable on macOS), so we don't list
            // it here — `.authorized` / `.provisional` are the macOS "can post"
            // states.
            let authed = settings.authorizationStatus == .authorized
                || settings.authorizationStatus == .provisional
            if !authed {
                // Not allowed to present — report the real status so the caller
                // can fall back to the applet and refresh its cache. Surface the
                // underlying requestAuthorization error (if any) in `detail` so a
                // permission/signing/handoff failure is diagnosable from the JSON
                // result rather than collapsing to a bare "not authorized".
                var fields: [String: Any] = [
                    "ok": false,
                    "status": statusString(settings.authorizationStatus),
                    "detail": authError?.localizedDescription ?? "not authorized to post notifications",
                ]
                if authError != nil { fields["authError"] = authError!.localizedDescription }
                finish(fields)
            }
            // CRITICAL (2026-06-20): for a "show me a banner" helper we want
            // BACKGROUND delivery — post, then EXIT quickly so the system applies
            // its DEFAULT presentation routing (banner + sound + Notification
            // Center, per the user's per-app settings). If we instead stay alive
            // and frontmost, delivery becomes FOREGROUND, where macOS asks our
            // `willPresent` delegate and — for a transient accessory helper — the
            // banner is suppressed / routed straight to history with no on-screen
            // banner (exactly the bug we hit). So we DO NOT activate the app and
            // DO NOT wait for `willPresent`; we just give `add()` a brief moment
            // to hand off to `usernoted`, then exit. (The `willPresent` delegate
            // is still registered as a harmless no-op for the rare foreground
            // case; click routing via `didReceive` relaunches the app.)
            let request = UNNotificationRequest(identifier: reqId, content: content, trigger: nil)
            center.add(request) { error in
                if let error = error {
                    finish(["ok": false, "status": "add_failed", "detail": error.localizedDescription])
                }
                // Give `usernoted` a brief moment to take ownership of the request
                // before we exit; the banner is then shown by the system after
                // we're gone (background delivery). This is intentionally small
                // (well under the hard timeout) — `add()`'s completion already
                // fires on successful enqueue, so this is just slack for the XPC
                // handoff, not a wait for on-screen render. Empirically reliable
                // on macOS 11–26; tune via this named constant if a future OS
                // needs more slack.
                DispatchQueue.main.asyncAfter(deadline: .now() + kPostAddExitDelaySec) {
                    finish(["ok": true, "status": "posted", "id": reqId])
                }
            }
        }
    }

case "await-click":
    // Click-relaunch path: we were re-opened (no args) so macOS can deliver a
    // banner click to our `didReceive` delegate, which opens the IDE/project and
    // terminates. We just keep the run loop alive long enough for that callback
    // to arrive. If NO click is pending (e.g. the app was opened directly from
    // Finder), the short backstop below exits cleanly so we never linger. This
    // window is deliberately small: `didReceive` fires near-immediately on a
    // real click. (Kept well under any caller timeout; this path has no caller.)
    DispatchQueue.global().asyncAfter(deadline: .now() + 3.0) {
        // No click arrived within the window → nothing to do; exit silently with
        // a parseable line (consumed by no one on this path).
        finish(["ok": true, "status": "no_click"], code: 0)
    }

default:
    finish(["ok": false, "status": "unknown_command", "detail": command], code: 2)
}

// Drive the run loop so the async UserNotifications callbacks fire. Every exit
// path above calls `finish(...)` → `exit(...)`, and the timeout backstop guarantees
// we never spin here forever.
app.run()
