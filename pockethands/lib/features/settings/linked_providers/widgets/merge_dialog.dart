// Three-button orphan-account merge dialog for Settings → Linked
// Providers (PRD §0 Scenario C, §4, AC-F5, T-LE-F5).
//
// When the user links a second provider whose account already has its
// own PocketHands data (an "orphan" account), the link callback 302s
// back with `?link=conflict&conflict_id=<id>`. T-LE-F6 parses that
// redirect and shows this dialog. The three choices each map to the
// `/merge` API (PRD §1.2) via [LinkedProvidersController.merge]:
//
//   "Keep current account" → strategy=abandon_orphan
//   "Migrate data"         → strategy=migrate_into_current
//   "Cancel"               → no API call; link aborted (Scenario C / C)
//
// The dialog drives the call through the controller (which refreshes
// the providers list on success), surfaces the outcome as a SnackBar,
// and pops with the resulting [MergeResult] (or null on cancel /
// failure) so the caller can chain follow-up UX.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../linked_providers_controller.dart';
import '../linked_providers_service.dart';

class MergeDialog extends ConsumerStatefulWidget {
  const MergeDialog({
    super.key,
    required this.orphanProviderId,
    this.orphanChats,
  });

  /// The orphan account's `<provider>:<numeric-id>` identity (e.g.
  /// `gitlab:7891011`), parsed from the link callback's `conflict_id`.
  /// Sent verbatim as the merge body's `orphan_provider_id`.
  final String orphanProviderId;

  /// Number of chats in the orphan account, surfaced in the link
  /// callback's `orphan_chats` param. Used only to make the explanatory
  /// copy concrete ("…with 3 chats"); null/0 → a generic phrasing.
  final int? orphanChats;

  /// Stable keys so widget tests (and future UX) can target each button
  /// independently of its visible label.
  static const Key keepCurrentKey = Key('merge-keep-current');
  static const Key migrateKey = Key('merge-migrate');
  static const Key cancelKey = Key('merge-cancel');

  /// Shows the dialog and resolves to the [MergeResult] once a merge
  /// completes, or `null` if the user cancelled or the merge failed.
  /// `barrierDismissible: false` so a stray tap outside can't abandon a
  /// conflict the user still needs to resolve.
  static Future<MergeResult?> show(
    BuildContext context, {
    required String orphanProviderId,
    int? orphanChats,
  }) {
    return showDialog<MergeResult>(
      context: context,
      barrierDismissible: false,
      builder: (_) => MergeDialog(
        orphanProviderId: orphanProviderId,
        orphanChats: orphanChats,
      ),
    );
  }

  @override
  ConsumerState<MergeDialog> createState() => _MergeDialogState();
}

class _MergeDialogState extends ConsumerState<MergeDialog> {
  /// True while a `/merge` call is in flight — disables every button so
  /// a double-tap can't fire two merges (or a Cancel mid-merge).
  bool _busy = false;

  Future<void> _runMerge(MergeStrategy strategy) async {
    // Capture context-bound objects BEFORE the await so we never touch
    // `context` across the async gap.
    final messenger = ScaffoldMessenger.maybeOf(context);
    final navigator = Navigator.of(context);
    setState(() => _busy = true);
    try {
      final result = await ref
          .read(linkedProvidersControllerProvider.notifier)
          .merge(
            orphanProviderId: widget.orphanProviderId,
            strategy: strategy,
          );
      messenger?.showSnackBar(
        SnackBar(content: Text(_successMessage(strategy))),
      );
      navigator.pop(result);
    } on LinkedProvidersException catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      messenger?.showSnackBar(
        SnackBar(content: Text(e.message ?? 'Could not merge accounts.')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final provider = _providerDisplayName(widget.orphanProviderId);
    return AlertDialog(
      title: Text('Link $provider account?'),
      content: SingleChildScrollView(
        child: Text(_bodyText(provider, widget.orphanChats)),
      ),
      actions: [
        TextButton(
          key: MergeDialog.cancelKey,
          onPressed: _busy ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        TextButton(
          key: MergeDialog.migrateKey,
          onPressed:
              _busy ? null : () => _runMerge(MergeStrategy.migrateIntoCurrent),
          child: const Text('Migrate data'),
        ),
        FilledButton.tonal(
          key: MergeDialog.keepCurrentKey,
          onPressed:
              _busy ? null : () => _runMerge(MergeStrategy.abandonOrphan),
          child: const Text('Keep current account'),
        ),
      ],
    );
  }

  static String _successMessage(MergeStrategy strategy) {
    switch (strategy) {
      case MergeStrategy.abandonOrphan:
        return 'Accounts linked. Your current account is unchanged.';
      case MergeStrategy.migrateIntoCurrent:
        return 'Accounts merged into your current account.';
    }
  }

  static String _bodyText(String provider, int? chats) {
    final chatPhrase = (chats != null && chats > 0)
        ? ' It already has its own PocketHands account with '
            '${chats == 1 ? '1 chat' : '$chats chats'}.'
        : ' It already has its own PocketHands account.';
    return 'This $provider account is not yet linked to the account '
        "you're signed in as.$chatPhrase\n\n"
        'Keep current account — link $provider but set its old account '
        'aside; your current account stays exactly as it is (the old '
        'account is archived, never deleted).\n\n'
        "Migrate data — copy the old $provider account's chats and "
        'settings into your current account, then link it.';
  }

  static String _providerDisplayName(String providerId) {
    final prefix = providerId.split(':').first;
    switch (prefix) {
      case 'github':
        return 'GitHub';
      case 'gitlab':
        return 'GitLab';
      default:
        return prefix.isEmpty ? 'this provider' : prefix;
    }
  }
}
