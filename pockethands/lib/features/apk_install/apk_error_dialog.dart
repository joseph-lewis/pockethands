// ApkBuildErrorDialog + "Send to AI" self-heal wiring (GoCode Build & Install
// APK Sub-PRD §3.6, T-IA7). When a build fails for a real repo/setup reason
// (NOT an infra/operator concern), the Install flow surfaces this dialog with a
// "Send to AI" button. Tapping it seeds a fresh GoCode chat — repo + ref +
// classified error + log tail + file/area context — so the agent can read the
// surrounding code, fix the build issue if it can, and tell the user to press
// Install again.
//
// IMPLEMENTATION: zero new server endpoints and no new chat engine. It reuses
// the exact same seeded-new-chat plumbing as "Continue in GoCode" — stage a
// one-shot [pendingIdeSeedProvider] for the repo, then navigate to
// [NewChatScreen], whose `initState` consumes the matching seed and prefills the
// composer (PRD §3.6 step 4). The seed builder + the "is this AI-fixable?" gate
// are pure functions so they unit-test without a live server, device, or router.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../conversations/chat_screen.dart';
import '../conversations/new_chat/new_chat_screen.dart' show NewChatHandoff;
import '../conversations/new_chat/sandbox_warmup_controller.dart';
import 'apk_build_service.dart';

/// Classified failure kinds that are GoCode infra / operator concerns
/// (PRD §3.6 "Boundary") — these are NOT sent to the user's AI (the user's repo
/// is fine; the build *service* hiccuped). Everything else with a classification
/// is a repo/setup error the agent can plausibly fix.
const Set<String> kApkInfraErrorKinds = <String>{
  'infra',
  'server_error',
  'build_service',
  'disk_full',
  'low_disk',
  'no_disk',
  'image_missing',
  'sdk_missing',
  'builder_unavailable',
  'timeout',
};

/// Whether a failed build is a repo/setup error worth offering "Send to AI"
/// (PRD §3.6). True only when the server actually classified the failure AND the
/// kind is not an infra/operator concern. An unclassified failure (e.g. a
/// dropped connection) or an infra failure returns false — the UI then shows a
/// plain "build service error, try again later" instead of seeding a chat.
bool isApkErrorAiFixable(ApkBuildResult? result) {
  if (result == null || !result.isError) return false;
  final kind = result.classified?['kind']?.trim().toLowerCase();
  if (kind == null || kind.isEmpty) return false;
  return !kApkInfraErrorKinds.contains(kind);
}

/// Soft cap on how much build log we inline into the seed message. A failed
/// Gradle/Flutter build can spew thousands of lines; we keep the TAIL (where the
/// actual error lives) and note the elision, mirroring [kIdeSeedMaxChars].
const int kApkErrorSeedMaxLogChars = 6000;

/// Build the seed first-message for the "Send to AI" self-heal flow (PRD §3.6
/// step 2). Frames the task plainly, carries the repo/ref/module + the server's
/// classified error + the offending file/area + the log tail, and asks the agent
/// to fix-then-tell-the-user-to-reinstall (or to say so if it can't). Pure +
/// exposed so it unit-tests with no router or live build.
String buildApkErrorSeed({
  required String repo,
  required String gitProvider,
  String? ref,
  String? moduleDir,
  required ApkBuildResult result,
}) {
  final classified = result.classified ?? const <String, String>{};
  String? pick(String key) {
    final v = classified[key];
    return (v != null && v.trim().isNotEmpty) ? v.trim() : null;
  }

  final kind = pick('kind') ?? result.errorReason ?? 'unknown';
  final hint = pick('hint');
  final file = pick('file') ?? pick('area');
  final line = pick('line');
  final fileArea = file == null
      ? null
      : (line != null && line.isNotEmpty ? '$file:$line' : file);

  final out = StringBuffer()
    ..writeln(
      'The GoCode "Install" build for this Android app failed. Please read the '
      'relevant code, fix the build issue if you can, commit/push per my git '
      'settings, then tell me to press Install again. If the fix needs secrets '
      'or config you don\'t have, say so clearly.',
    )
    ..writeln()
    ..writeln('Repo: $repo ($gitProvider)')
    ..writeln('Ref: ${(ref != null && ref.isNotEmpty) ? ref : '(default branch)'}')
    ..writeln(
      'Module: ${(moduleDir != null && moduleDir.isNotEmpty) ? moduleDir : '(repo root)'}',
    );
  if (result.errorStage != null && result.errorStage!.isNotEmpty) {
    out.writeln('Failed stage: ${result.errorStage}');
  }
  out.writeln('Error kind: $kind');
  if (hint != null) out.writeln('Hint: $hint');
  if (fileArea != null) out.writeln('Where: $fileArea');

  final log = result.logTail?.trim();
  if (log != null && log.isNotEmpty) {
    var tail = log;
    var truncated = false;
    if (tail.length > kApkErrorSeedMaxLogChars) {
      tail = tail.substring(tail.length - kApkErrorSeedMaxLogChars);
      truncated = true;
    }
    out
      ..writeln()
      ..writeln('Build log${truncated ? ' (tail)' : ''}:')
      ..writeln('```')
      ..writeln(tail)
      ..writeln('```');
  }
  return out.toString().trim();
}

/// Show the build-failure dialog (PRD §3.6). Resolves `true` when the user taps
/// "Send to AI", `false`/`null` on dismiss. Caller is responsible for the actual
/// seed-and-navigate (so the dialog stays free of router/provider coupling and
/// unit-tests on its own).
Future<bool?> showApkErrorDialog(
  BuildContext context, {
  required ApkBuildResult result,
  String? message,
}) {
  return showDialog<bool>(
    context: context,
    builder: (_) => ApkBuildErrorDialog(result: result, message: message),
  );
}

/// The build-failure dialog body. Shows the human summary + the server hint +
/// the classified kind + a scrollable log tail, with "Close" and "Send to AI".
class ApkBuildErrorDialog extends StatelessWidget {
  const ApkBuildErrorDialog({super.key, required this.result, this.message});

  final ApkBuildResult result;
  final String? message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    final summary = message ??
        result.classified?['hint'] ??
        result.errorReason ??
        'The build failed.';
    final kind = result.classified?['kind'];
    final log = result.logTail?.trim();

    return AlertDialog(
      key: const ValueKey('apk-error-dialog'),
      icon: Icon(Icons.error_outline, color: scheme.error),
      title: const Text('Build failed'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(summary, style: text.bodyMedium),
            if (kind != null && kind.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                'Cause: $kind',
                style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ],
            if (log != null && log.isNotEmpty) ...[
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  _logPreview(log),
                  style: text.bodySmall?.copyWith(
                    fontFamily: 'monospace',
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 12),
            Text(
              'Send this to the GoCode AI to try a fix, then press Install again.',
              style: text.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          key: const ValueKey('apk-error-close-button'),
          onPressed: () => Navigator.of(context).pop(false),
          child: const Text('Close'),
        ),
        FilledButton.icon(
          key: const ValueKey('apk-send-to-ai-button'),
          onPressed: () => Navigator.of(context).pop(true),
          icon: const Icon(Icons.auto_fix_high),
          label: const Text('Fix with AI'),
        ),
      ],
    );
  }

  /// Keep the last few lines of the log for the dialog preview (the full tail
  /// rides the seed message; the dialog just needs a glance).
  static String _logPreview(String log) {
    const maxChars = 600;
    return log.length > maxChars ? '…${log.substring(log.length - maxChars)}' : log;
  }
}

/// Stage the error seed for [repo] and navigate to [NewChatScreen] (PRD §3.6
/// step 2/4). Reuses the "Continue in GoCode" one-shot ([pendingIdeSeedProvider])
/// — NewChatScreen consumes the seed only when its own repo matches, so an error
/// seed for `a/b` can never prefill a chat for `c/d`. Captures the router before
/// any await-free navigation so it stays analyzer-clean across the gap.
void sendApkErrorToAi(
  BuildContext context,
  WidgetRef ref, {
  required String repo,
  required String gitProvider,
  String? gitRef,
  String? moduleDir,
  required ApkBuildResult result,
}) {
  final router = GoRouter.of(context);
  final seed = buildApkErrorSeed(
    repo: repo,
    gitProvider: gitProvider,
    ref: gitRef,
    moduleDir: moduleDir,
    result: result,
  );
  // G1: skip the launcher — go straight to ChatScreen.
  final conversationId = generateConversationUuidV4();
  ref
      .read(sandboxWarmupControllerProvider(conversationId).notifier)
      .warmUp(
        conversationId: conversationId,
        selectedRepository: repo,
        gitProvider: gitProvider,
        selectedBranch: gitRef,
      );
  router.pushNamed(
    ChatScreen.routeName,
    pathParameters: {'id': conversationId},
    extra: NewChatHandoff(
      repository: repo,
      gitProvider: gitProvider,
      selectedBranch: gitRef,
      initialMessage: seed,
      localTitleHint: 'Fix build error',
    ),
  );
}
