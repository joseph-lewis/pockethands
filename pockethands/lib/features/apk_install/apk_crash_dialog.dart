// ApkCrashDialog + "Send to AI" runtime self-heal wiring (GoCode Post-Install
// Runtime-Crash Self-Heal Sub-PRD §3.4/§3.5, T-RC4). This is the RUNTIME analog
// of apk_error_dialog.dart's build-failure surface: after a server-built APK
// installs and is opened, if a launch-window crash is detected (T-RC2 native +
// T-RC3 watcher), this dialog tells the user plainly and offers "Send to AI" —
// which seeds a fresh GoCode chat with the runtime crash signature so the agent
// can read the code, fix the runtime bug, push, and tell the user to REBUILD +
// reinstall (a source fix needs a fresh APK, not just a reinstall).
//
// IMPLEMENTATION: zero new server endpoints and no new chat engine. It reuses
// the exact same seeded-new-chat plumbing as the build-failure flow and
// "Continue in GoCode" — stage a one-shot [pendingIdeSeedProvider] for the repo,
// then navigate to [NewChatScreen]. The seed builder + the classifier gate live
// in apk_crash.dart (T-RC1) as pure functions so they unit-test without a live
// server, device, or router. The dialog itself stays free of router/provider
// coupling (the caller does the seed-and-navigate) so it widget-tests on its own.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../conversations/new_chat/new_chat_screen.dart';
import '../ide_chats/continue_in_gocode.dart';
import 'apk_crash.dart';

/// Show the runtime-crash dialog (PRD §3.4). Resolves `true` when the user taps
/// "Send to AI", `false`/`null` on dismiss. The caller does the actual
/// seed-and-navigate via [sendApkCrashToAi] (keeps the dialog router-free).
Future<bool?> showApkCrashDialog(
  BuildContext context, {
  required ApkCrashReport crash,
  String? appLabel,
}) {
  return showDialog<bool>(
    context: context,
    builder: (_) => ApkCrashDialog(crash: crash, appLabel: appLabel),
  );
}

/// The runtime-crash dialog body (mirrors [ApkBuildErrorDialog], runtime
/// flavour). For a detected fatal it shows the exception class as the cause line
/// + a scrollable stack/log tail. For the `unavailable` case (log access denied
/// on a locked-down device) it renders the SOFTER "couldn't auto-detect" copy and
/// the same Send-to-AI button — the user asserting it crashed is enough to seed a
/// chat (PRD §3.4). Never claims "it crashed" when it couldn't confirm.
class ApkCrashDialog extends StatelessWidget {
  const ApkCrashDialog({super.key, required this.crash, this.appLabel});

  final ApkCrashReport crash;

  /// Optional friendly app name; falls back to a generic "The app".
  final String? appLabel;

  bool get _unconfirmed =>
      crash.availability == ApkCrashAvailability.unavailable;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final label =
        (appLabel != null && appLabel!.trim().isNotEmpty) ? appLabel!.trim() : 'The app';

    final String title;
    final String summary;
    if (_unconfirmed) {
      title = 'Did it crash?';
      summary = "GoCode couldn't read the crash log on this device, so it can't "
          'confirm whether $label crashed when you opened it. If it did crash, '
          'send it to the GoCode AI to take a look.';
    } else {
      title = '$label crashed';
      summary = '$label crashed when it was opened. The runtime error is below — '
          'send it to the GoCode AI to try a fix.';
    }

    final exceptionClass = crash.exceptionClass?.trim();
    final tail = crash.logTail.trim();

    return AlertDialog(
      key: const ValueKey('apk-crash-dialog'),
      icon: Icon(
        _unconfirmed ? Icons.help_outline : Icons.error_outline,
        color: _unconfirmed ? scheme.tertiary : scheme.error,
      ),
      title: Text(title),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(summary, style: text.bodyMedium),
            if (!_unconfirmed &&
                exceptionClass != null &&
                exceptionClass.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                'Cause: $exceptionClass',
                style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
            if (tail.isNotEmpty) ...[
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                constraints: const BoxConstraints(maxHeight: 220),
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: SingleChildScrollView(
                  child: Text(
                    _logPreview(tail),
                    style: text.bodySmall?.copyWith(
                      fontFamily: 'monospace',
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ),
              ),
            ],
            const SizedBox(height: 12),
            Text(
              _unconfirmed
                  ? 'Sending it to the AI starts a chat where you can describe '
                      'what you saw.'
                  : "A runtime fix changes the source, so you'll rebuild + "
                      'reinstall the app afterward.',
              style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('apk-crash-close-button'),
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Close'),
        ),
        FilledButton.icon(
          key: const ValueKey('apk-crash-send-to-ai-button'),
          onPressed: () => Navigator.of(context).pop(true),
          icon: const Icon(Icons.auto_fix_high),
          label: const Text('Send to AI'),
        ),
      ],
    );
  }

  /// Keep the last chunk of the fatal block for the dialog preview (the full
  /// tail rides the seed message; the dialog just needs a glance).
  static String _logPreview(String log) {
    const maxChars = 1200;
    return log.length > maxChars
        ? '…${log.substring(log.length - maxChars)}'
        : log;
  }
}

/// Stage the runtime-crash seed for [repo] and navigate to [NewChatScreen]
/// (PRD §3.5, mirrors `sendApkErrorToAi`). Reuses the "Continue in GoCode"
/// one-shot ([pendingIdeSeedProvider]) — NewChatScreen consumes the seed only
/// when its own repo matches, so a crash seed for `a/b` can never prefill a chat
/// for `c/d`. Captures the router before any await-free navigation so it stays
/// analyzer-clean across the gap.
void sendApkCrashToAi(
  BuildContext context,
  WidgetRef ref, {
  required String repo,
  required String gitProvider,
  String? gitRef,
  String? moduleDir,
  required ApkCrashReport crash,
}) {
  final router = GoRouter.of(context);
  final seed = buildApkCrashSeed(
    repo: repo,
    gitProvider: gitProvider,
    ref: gitRef,
    moduleDir: moduleDir,
    crash: crash,
  );
  ref.read(pendingIdeSeedProvider.notifier).state =
      PendingIdeSeed(repoFullName: repo, seed: seed);
  router.pushNamed(
    NewChatScreen.routeName,
    queryParameters: <String, String>{
      'repo': repo,
      'gitProvider': gitProvider,
    },
  );
}
