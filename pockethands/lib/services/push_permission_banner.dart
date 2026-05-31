// PushPermissionBanner — the "notifications are off, tap to enable"
// nudge shown when the Android 13+ POST_NOTIFICATIONS runtime
// permission was denied (Phase 7 tracker line: "add an Android 13+
// POST_NOTIFICATIONS runtime permission prompt at a sensible moment
// (first sign-in or first ralph start, not cold launch); handle
// denial gracefully (in-app banner: notifications off, tap to
// enable)").
//
// How the pieces fit:
//   - The OS prompt itself fires from [FcmLifecycleCoordinator.onSignedIn]
//     (the first-sign-in transition, NOT a cold launch), which calls
//     `PushNotificationService.requestPermission()`. On Android 13+ that
//     is what surfaces the POST_NOTIFICATIONS dialog (firebase_messaging
//     maps `requestPermission()` onto the runtime permission request).
//   - The coordinator routes the outcome into
//     [pushPermissionStatusProvider]. This banner watches that provider
//     and renders ONLY while the value is [PushPermissionStatus.denied];
//     on `granted` / `notDetermined` / `null` it collapses to a
//     zero-size box, so callers can include it unconditionally (same
//     contract as `FirstSignInBanner`).
//   - "Enable" re-invokes `requestPermission()` and re-writes the
//     provider. If the user granted it on the second prompt the banner
//     self-dismisses (status flips to `granted`). A permanent Android
//     denial won't re-show the system dialog — routing the user to the
//     OS app-settings page for that case needs a settings-deeplink
//     plugin and is left as a follow-up; re-requesting is the bounded,
//     dependency-free behaviour for this iter.
//   - "Not now" clears the provider back to `null` so the nudge hides
//     for the rest of the session without persisting anything (a fresh
//     sign-in re-evaluates the real OS permission state).
//
// Mounted under the Home screen body, directly below `FirstSignInBanner`.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'push_notification_service.dart';

/// Banner copy shown when push permission is denied.
const String kPushPermissionDeniedBannerText =
    'Notifications are off. Turn them on to hear when your agent '
    'finishes, errors, or needs your input.';

/// Non-blocking banner surfaced when the OS push permission is
/// [PushPermissionStatus.denied]. Collapses to nothing otherwise, so
/// it can be included unconditionally in a layout.
class PushPermissionBanner extends ConsumerWidget {
  const PushPermissionBanner({super.key});

  /// Widget key on the banner itself — lets tests assert presence.
  static const ValueKey<String> bannerKey =
      ValueKey<String>('push-permission-denied-banner');

  /// Widget key on the "Enable" (re-request) action.
  static const ValueKey<String> enableKey =
      ValueKey<String>('push-permission-banner-enable');

  /// Widget key on the "Not now" (dismiss-for-session) action.
  static const ValueKey<String> dismissKey =
      ValueKey<String>('push-permission-banner-dismiss');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(pushPermissionStatusProvider);
    if (status != PushPermissionStatus.denied) {
      return const SizedBox.shrink();
    }

    final scheme = Theme.of(context).colorScheme;
    return MaterialBanner(
      key: bannerKey,
      backgroundColor: scheme.surfaceContainerHighest,
      padding: const EdgeInsets.fromLTRB(16, 12, 8, 0),
      leading: Icon(Icons.notifications_off_outlined, color: scheme.primary),
      content: const Text(kPushPermissionDeniedBannerText),
      actions: [
        TextButton(
          key: dismissKey,
          onPressed: () =>
              ref.read(pushPermissionStatusProvider.notifier).state = null,
          child: const Text('Not now'),
        ),
        TextButton(
          key: enableKey,
          onPressed: () => unawaited(_requestAgain(ref)),
          child: const Text('Enable'),
        ),
      ],
    );
  }

  /// Re-ask the OS for push permission and record the new outcome. If
  /// the user grants it this time the banner self-hides (status flips
  /// off `denied`).
  Future<void> _requestAgain(WidgetRef ref) async {
    final service = ref.read(pushNotificationServiceProvider);
    final status = await service.requestPermission();
    ref.read(pushPermissionStatusProvider.notifier).state = status;
  }
}
