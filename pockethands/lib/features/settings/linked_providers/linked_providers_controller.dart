// Riverpod controller for the Settings → Linked Providers screen
// (PRD §1.2, T-GL-F4). Holds the `AsyncValue<List<LinkedProvider>>`
// that `linked_providers_screen.dart` (T-GL-F5) renders and exposes
// three user-driven actions:
//
//   refresh()       → re-fetch `GET /api/v1/auth/linked-providers`
//   linkGitlab()    → kick off the OAuth handoff via
//                     [GitlabLinkService]; on `LinkResult.ok` →
//                     `refresh()` so the new GitLab row appears
//   unlinkGitlab()  → call `DELETE /…/linked-providers/gitlab` →
//                     `refresh()`
//
// Unsupported-server signal (PRD §1.5):
//
//   When a linking action hits 503 (`gitlab_oauth_not_configured`)
//   we set the sibling [gitlabLinkingUnsupportedProvider] to `true`
//   so the screen can render the "GitLab linking is not enabled on
//   this server" banner WITHOUT conflating it with a generic
//   `AsyncError`. The tracker line for T-GL-F4 says
//   `AsyncNotifier<List<LinkedProvider>>` — we keep that literal
//   value type so the GET response (which T-GL-S21 pins as always
//   200) maps cleanly to `AsyncData(list)`, and surface "linking is
//   disabled" out-of-band via the sibling flag rather than inventing
//   a wrapper state class. Two providers, one source of truth.
//
//   `build()` deliberately does NOT toggle the flag from inside an
//   `on LinkedProvidersException` catch — mutating another provider
//   during a provider's own build is fragile in Riverpod, and v1's
//   server contract guarantees GET never replies 503 anyway. The
//   action methods ([unlinkGitlab], [linkGitlab]) are where the
//   flag gets set, which is the only place a 503 can actually
//   surface in practice.

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/auth/auth_controller.dart';
import '../../../core/server/server_config.dart';
import 'gitlab_link_service.dart';
import 'linked_provider.dart';
import 'linked_providers_service.dart';

/// Reactive "GitLab linking is disabled on this server" flag. Default
/// `false`; flipped to `true` by [LinkedProvidersController] the
/// first time a linking action returns 503
/// (`gitlab_oauth_not_configured`). Distinct from the controller's
/// `AsyncError` state so the screen (T-GL-F5) can render the
/// explanatory banner instead of a generic error UI. Never flipped
/// back to `false` automatically — the server's env vars don't
/// change inside a single session, and a full app restart re-builds
/// providers from scratch.
final gitlabLinkingUnsupportedProvider = StateProvider<bool>((_) => false);

class LinkedProvidersController
    extends AsyncNotifier<List<LinkedProvider>> {
  @override
  Future<List<LinkedProvider>> build() async {
    return _fetchList();
  }

  /// Re-fetches the providers list and pushes the result into [state].
  /// Sets `AsyncLoading` first so the screen can show a spinner over
  /// the previous data; on failure the [AsyncError] carries the
  /// underlying [LinkedProvidersException] verbatim so the UI can
  /// surface the reason / status code.
  Future<void> refresh() async {
    state = const AsyncValue.loading();
    state = await AsyncValue.guard(_fetchList);
  }

  /// Drives the GitLab account-link handoff via [GitlabLinkService]
  /// using the active session's JWT. Returns the parsed [LinkResult]
  /// to the caller (the screen surfaces a SnackBar / dialog based on
  /// the reason). On [LinkResultOk] we call [refresh] so the new
  /// GitLab row appears in the list immediately.
  ///
  /// Never throws — every failure mode (no signed-in account, OAuth
  /// cancellation, network error, malformed callback) collapses to a
  /// [LinkResult.failed] for the UI layer. Caller is expected to
  /// inspect the result before assuming success.
  Future<LinkResult> linkGitlab() async {
    final account = ref.read(authControllerProvider).valueOrNull;
    if (account == null) {
      // No signed-in account → there is no JWT to ride into the
      // link-start endpoint. This shouldn't happen in practice (the
      // router gates the Settings screen behind a signed-in account),
      // but surface it as a typed failure rather than throwing so the
      // UI handles it identically to other failure modes.
      return const LinkResult.failed('not_signed_in');
    }
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final linkService = ref.read(gitlabLinkServiceProvider);
    final result = await linkService.link(
      serverBaseUrl: baseUrl,
      jwt: account.jwt,
    );
    if (result is LinkResultOk) {
      await refresh();
    }
    return result;
  }

  /// Calls `DELETE /api/v1/auth/linked-providers/gitlab` and then
  /// [refresh]es so the screen reflects the removal. A 503 reply
  /// (linking disabled on this server) flips the
  /// [gitlabLinkingUnsupportedProvider] flag but is NOT rethrown —
  /// from the user's perspective the GitLab entry is gone either
  /// way (the server never had it as a writeable key), so the UX
  /// outcome matches the happy path.
  ///
  /// Any other [LinkedProvidersException] is rethrown so the caller
  /// can surface a SnackBar; the underlying providers list is
  /// re-fetched even on failure so the screen recovers from a
  /// transient blip.
  Future<void> unlinkGitlab() async {
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final service = ref.read(linkedProvidersServiceProvider);
    try {
      await service.unlinkGitlab(baseUrl: baseUrl);
    } on LinkedProvidersException catch (e) {
      if (e.reason == LinkedProvidersException.reasonUnsupported) {
        ref.read(gitlabLinkingUnsupportedProvider.notifier).state = true;
        await refresh();
        return;
      }
      // Re-fetch so a transient error doesn't leave the UI showing
      // stale "unlinking…" state, then rethrow for the caller to
      // surface to the user.
      await refresh();
      rethrow;
    }
    await refresh();
  }

  /// Calls `DELETE /api/v1/auth/linked-providers/github` and then
  /// [refresh]es so the screen reflects the removal. Symmetric to
  /// [unlinkGitlab] — used when GitHub is a *linked secondary* (the
  /// canonical primary is GitLab) and the user removes it.
  ///
  /// The server refuses (400 `cannot_unlink_primary_provider`) when
  /// GitHub is the caller's canonical primary AND no other provider is
  /// linked (PRD §0 Scenario E). The Linked-Providers screen disables
  /// the primary's unlink affordance in that state, so this method
  /// normally only runs against a removable secondary; if a 400 does
  /// arrive (race / out-of-date UI) the [LinkedProvidersException] is
  /// rethrown for the caller to surface, after a [refresh] so the UI
  /// recovers from a transient blip.
  Future<void> unlinkGithub() async {
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final service = ref.read(linkedProvidersServiceProvider);
    try {
      await service.unlinkGithub(baseUrl: baseUrl);
    } on LinkedProvidersException {
      await refresh();
      rethrow;
    }
    await refresh();
  }

  /// Resolves an outstanding orphan-account link-conflict (PRD §0
  /// Scenario C) by calling `POST /api/v1/auth/linked-providers/merge`
  /// with [strategy] against [orphanProviderId]. Drives the merge
  /// dialog (T-LE-F5): "Keep current account" → [MergeStrategy.abandonOrphan],
  /// "Migrate data" → [MergeStrategy.migrateIntoCurrent].
  ///
  /// On success [refresh]es so the newly-linked provider appears in the
  /// list, then returns the [MergeResult]. On failure the
  /// [LinkedProvidersException] is rethrown (after a [refresh] so the UI
  /// recovers from a transient blip) for the dialog to surface in a
  /// SnackBar.
  Future<MergeResult> merge({
    required String orphanProviderId,
    required MergeStrategy strategy,
  }) async {
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final service = ref.read(linkedProvidersServiceProvider);
    final MergeResult result;
    try {
      result = await service.merge(
        baseUrl: baseUrl,
        orphanProviderId: orphanProviderId,
        strategy: strategy,
      );
    } on LinkedProvidersException {
      await refresh();
      rethrow;
    }
    await refresh();
    return result;
  }

  Future<List<LinkedProvider>> _fetchList() {
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final service = ref.read(linkedProvidersServiceProvider);
    return service.list(baseUrl: baseUrl);
  }
}

/// Riverpod-injectable singleton. Tests override this provider with a
/// controller wired to mocked [linkedProvidersServiceProvider] and
/// [gitlabLinkServiceProvider] so the round-trips covered by
/// T-GL-F10 run without real network / `flutter_web_auth_2` calls.
final linkedProvidersControllerProvider =
    AsyncNotifierProvider<LinkedProvidersController, List<LinkedProvider>>(
  LinkedProvidersController.new,
);
