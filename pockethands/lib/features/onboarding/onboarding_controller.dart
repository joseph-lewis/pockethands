// Riverpod state for the 3-step onboarding wizard (PRD §7.8).
//
// Holds the in-flight values the user is entering across pages — base URL,
// reachability probe result, OAuth outcome, finish-in-flight flag — so
// swiping back and forth in the PageView doesn't lose work. Successful
// sign-ins are persisted via [accountStoreProvider] (secure storage
// keyed by `account.<github_user_id>` with an `active_account` pointer
// — PRD §3.6 + §7.8). Reachable-state and in-flight messages remain in
// memory.
//
// Step layout (PRD §7.8, post-2026-05-27 single-tenant simplification):
//   0 — Welcome / pitch / "Get Started"
//   1 — "Sign in with GitHub" OAuth flow
//   2 — "Almost done — pick a default model" (post-sign-in confirmation)
//
// The old step 1 ("Server URL + Test connection") was removed from the
// visible flow because we now ship as a single-tenant hosted product —
// every user just hits `kDefaultServerBaseUrl` (oh.jeltechsolutions.com)
// and gets their own per-user docker sandbox after GitHub sign-in. The
// `baseUrl` / `pingStatus` / `probeServer` fields below are KEPT (not
// removed) so we can re-add the page if self-hosting comes back — see
// `onboarding_screen.dart` header and `steps/server_url_step.dart`.
//
// After step 2 the controller calls
// [OnboardingCompletionController.markCompleted], which flips the
// persisted flag the router redirect reads — sending the just-finished
// user from `/onboarding` to `/`.

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/api/api_client.dart';
import '../../core/auth/account.dart';
import '../../core/auth/account_store.dart';
import '../../core/auth/auth_controller.dart';
import '../../core/auth/github_oauth_service.dart';
import '../../core/auth/gitlab_oauth_service.dart';
import '../../core/server/server_config.dart'
    show kDefaultServerBaseUrl, serverConfigProvider;
import '../projects/app_conversations_service.dart'
    show appConversationsSearchProvider;
import '../projects/git_repositories_service.dart'
    show gitRepositoriesAllProvidersSearchProvider;
import '../settings/linked_providers/linked_providers_controller.dart'
    show linkedProvidersControllerProvider;
import 'onboarding_completion_store.dart';

// `kDefaultServerBaseUrl` is re-exported below so existing imports of
// `onboarding_controller.dart` (notably the widget tests) keep working
// without rewriting their imports. The canonical declaration lives in
// `core/server/server_config.dart`.
export '../../core/server/server_config.dart' show kDefaultServerBaseUrl;

enum PingStatus { idle, probing, reachable, unreachable }

enum SignInStatus { idle, signingIn, success, cancelled, notAllowed, error }

@immutable
class OnboardingState {
  const OnboardingState({
    required this.currentStep,
    required this.baseUrl,
    required this.pingStatus,
    this.pingMessage,
    required this.signInStatus,
    this.signInMessage,
    this.signInGithubLogin,
    this.jwt,
    this.isFinishing = false,
  });

  factory OnboardingState.initial() => const OnboardingState(
        currentStep: 0,
        baseUrl: kDefaultServerBaseUrl,
        pingStatus: PingStatus.idle,
        signInStatus: SignInStatus.idle,
      );

  /// 0 = welcome, 1 = sign in with GitHub,
  /// 2 = "Almost done — pick a default model" (PRD §7.8, post-2026-05-27).
  ///
  /// The `baseUrl` field below is still populated (always from
  /// [kDefaultServerBaseUrl]) so the sign-in step's OAuth round-trip
  /// has a server to point at, but it's no longer surfaced as a step
  /// in the PageView — see file header.
  final int currentStep;
  final String baseUrl;
  final PingStatus pingStatus;
  final String? pingMessage;
  final SignInStatus signInStatus;
  final String? signInMessage;
  final String? signInGithubLogin;

  /// JWT captured from the OAuth callback. Persisted via
  /// [accountStoreProvider] alongside the active-account pointer; the
  /// in-memory copy here lets the wizard greet the user by handle on
  /// step 4 without re-reading the store.
  final String? jwt;

  /// True while [OnboardingController.finishOnboarding] is in flight —
  /// disables the step-4 Finish button so a double-tap can't
  /// double-flip the persisted completion flag.
  final bool isFinishing;

  bool get canAdvanceFromBaseUrl => pingStatus == PingStatus.reachable;
  bool get isSignedIn => signInStatus == SignInStatus.success && jwt != null;

  OnboardingState copyWith({
    int? currentStep,
    String? baseUrl,
    PingStatus? pingStatus,
    Object? pingMessage = _sentinel,
    SignInStatus? signInStatus,
    Object? signInMessage = _sentinel,
    Object? signInGithubLogin = _sentinel,
    Object? jwt = _sentinel,
    bool? isFinishing,
  }) {
    return OnboardingState(
      currentStep: currentStep ?? this.currentStep,
      baseUrl: baseUrl ?? this.baseUrl,
      pingStatus: pingStatus ?? this.pingStatus,
      pingMessage: identical(pingMessage, _sentinel)
          ? this.pingMessage
          : pingMessage as String?,
      signInStatus: signInStatus ?? this.signInStatus,
      signInMessage: identical(signInMessage, _sentinel)
          ? this.signInMessage
          : signInMessage as String?,
      signInGithubLogin: identical(signInGithubLogin, _sentinel)
          ? this.signInGithubLogin
          : signInGithubLogin as String?,
      jwt: identical(jwt, _sentinel) ? this.jwt : jwt as String?,
      isFinishing: isFinishing ?? this.isFinishing,
    );
  }

  static const Object _sentinel = Object();
}

class OnboardingController extends Notifier<OnboardingState> {
  @override
  OnboardingState build() => OnboardingState.initial();

  /// Total number of pages in the wizard. The PageView in
  /// [OnboardingScreen] and the step-indicator dots derive their
  /// count from this constant. Dropped from 4 → 3 on 2026-05-27 when
  /// the Server-URL page was removed from the visible flow (PRD §7.8
  /// + file header).
  static const int totalSteps = 3;

  void goToStep(int step) {
    state = state.copyWith(currentStep: step.clamp(0, totalSteps - 1));
  }

  void next() => goToStep(state.currentStep + 1);
  void back() => goToStep(state.currentStep - 1);

  /// Mark the wizard as completed — called from step 4 once the user
  /// has tapped "Finish setup". Persists the flag through
  /// [OnboardingCompletionController.markCompleted]; the router
  /// redirect subscribes to [onboardingCompletedProvider] and sends
  /// the now-completed signed-in user from `/onboarding` to `/` on
  /// the next refresh.
  Future<void> finishOnboarding() async {
    if (state.isFinishing) return;
    state = state.copyWith(isFinishing: true);
    try {
      await ref
          .read(onboardingCompletionControllerProvider.notifier)
          .markCompleted();
    } finally {
      // The router redirect fires off the completion-flag flip and
      // tears this widget down on the next frame; leave `isFinishing`
      // true on success so a stray rebuild doesn't briefly re-enable
      // the button. If the persist throws, restore the false state so
      // the user can retry.
      if (ref.read(onboardingCompletedProvider) != true) {
        state = state.copyWith(isFinishing: false);
      }
    }
  }

  void setBaseUrl(String value) {
    // Editing the URL invalidates any previous probe result.
    state = state.copyWith(
      baseUrl: value,
      pingStatus: PingStatus.idle,
      pingMessage: null,
    );
  }

  Future<void> probeServer() async {
    state = state.copyWith(
      pingStatus: PingStatus.probing,
      pingMessage: null,
    );
    final client = ref.read(apiClientProvider);
    final result = await client.pingServer(state.baseUrl);
    if (result.ok) {
      state = state.copyWith(
        pingStatus: PingStatus.reachable,
        pingMessage: 'Server is reachable.',
      );
    } else {
      state = state.copyWith(
        pingStatus: PingStatus.unreachable,
        pingMessage: result.message ?? 'Could not reach the server.',
      );
    }
  }

  /// Invalidate the auth-dependent data providers so the post-sign-in
  /// Home re-fetches with the freshly-minted JWT instead of showing a
  /// result cached during the brief pre-JWT window (issue: GitLab
  /// projects only appeared after a manual app restart). The home page
  /// builds its repo query from `linkedProvidersControllerProvider`, so
  /// invalidating that one is the critical fix — without it the linked
  /// list stays at its build()-time value (GitHub-only / empty) and the
  /// repo fan-out never includes GitLab. The two search families are
  /// invalidated too in case they cached an empty/partial result before
  /// the token was active.
  void _refreshAuthDependentData() {
    ref.invalidate(linkedProvidersControllerProvider);
    ref.invalidate(appConversationsSearchProvider);
    ref.invalidate(gitRepositoriesAllProvidersSearchProvider);
  }

  Future<void> signInWithGitHub() async {
    state = state.copyWith(
      signInStatus: SignInStatus.signingIn,
      signInMessage: null,
      signInGithubLogin: null,
    );
    final service = ref.read(githubOAuthServiceProvider);
    final normalized = ApiClient.normalizeBaseUrl(state.baseUrl);
    if (normalized == null) {
      state = state.copyWith(
        signInStatus: SignInStatus.error,
        signInMessage: 'Server URL is invalid — go back and fix it.',
      );
      return;
    }
    final outcome = await service.signIn(serverBaseUrl: normalized);
    switch (outcome.kind) {
      case GitHubOAuthOutcomeKind.success:
        final jwt = outcome.jwt;
        final claims = jwt != null ? JwtClaims.tryDecode(jwt) : null;
        if (jwt == null || claims == null) {
          // Server returned a token we couldn't read the `sub` claim
          // out of — treat as a server error rather than silently
          // ignoring the failure (PRD §3.6: numeric user id is the
          // backbone of per-user isolation).
          state = state.copyWith(
            signInStatus: SignInStatus.error,
            signInMessage: 'Server returned an unreadable token. Try again.',
          );
          return;
        }
        // `login` from the JWT (server-minted) takes precedence over
        // any `?login=...` query param — the JWT is the authoritative
        // source. Fall back to the callback param for UI labels only.
        final login = claims.login ?? outcome.githubLogin;
        final account = Account(
          userId: claims.sub,
          jwt: jwt,
          // Persist the refresh token (when the hardened server issued
          // one) in the same secure-storage row as the JWT — PRD §1.3
          // Fix C. Older servers omit it; `refreshToken` is then null and
          // the app keeps the legacy 30-day re-login behavior.
          refreshToken: outcome.refreshToken,
          login: login,
        );
        await ref.read(accountStoreProvider).upsert(account);
        // Promote the wizard-local base URL to the app-wide server
        // config so the post-onboarding HomeScreen's status pill pings
        // the URL the user just confirmed (PRD §7.1).
        ref.read(serverConfigProvider.notifier).setBaseUrl(normalized);
        // Refresh the auth-state cache. The router redirect now ALSO
        // consults [onboardingCompletedProvider]: while that flag is
        // `false` (the wizard hasn't finished yet) the signed-in user
        // is allowed to stay on `/onboarding` so step 4 can render
        // (PRD §7.8 4-step wizard). Done after `upsert` so the
        // controller reads the freshly-active row from storage.
        await ref.read(authControllerProvider.notifier).refresh();
        // Re-fetch linked providers + repos + chats with the new JWT so
        // the Home shows everything immediately (no app restart needed).
        _refreshAuthDependentData();
        state = state.copyWith(
          // Advance to the final step (currentStep = 2 in the new
          // 3-step wizard — "Almost done — pick a default model") so
          // the PageView animates onto the default-model confirmation
          // as soon as the OAuth round-trip resolves. The user never
          // has to tap a "Next" after the sign-in step. (Was
          // currentStep: 3 in the old 4-step wizard before the
          // Server-URL page was dropped on 2026-05-27.)
          currentStep: 2,
          signInStatus: SignInStatus.success,
          jwt: jwt,
          signInGithubLogin: login,
          signInMessage: null,
        );
      case GitHubOAuthOutcomeKind.cancelled:
        state = state.copyWith(
          signInStatus: SignInStatus.cancelled,
          signInMessage: 'Sign-in cancelled. Try again when ready.',
        );
      case GitHubOAuthOutcomeKind.notAllowed:
        final who = outcome.githubLogin ?? 'this GitHub account';
        state = state.copyWith(
          signInStatus: SignInStatus.notAllowed,
          signInGithubLogin: outcome.githubLogin,
          signInMessage:
              "This PocketHands workspace hasn't been opened to $who yet. "
              'Ask the workspace owner to grant you access.',
        );
      case GitHubOAuthOutcomeKind.serverError:
        state = state.copyWith(
          signInStatus: SignInStatus.error,
          signInMessage: outcome.message ?? 'Server rejected sign-in.',
        );
      case GitHubOAuthOutcomeKind.ioError:
        state = state.copyWith(
          signInStatus: SignInStatus.error,
          signInMessage: outcome.message ?? 'Could not start OAuth flow.',
        );
    }
  }

  /// GitLab sign-in surface (PRD "Login With Either" §1.2 row 2 / AC-F2).
  ///
  /// Mirror of [signInWithGitHub]: same `flutter_web_auth_2` invocation,
  /// only the server path differs (`/auth/gitlab/login` via
  /// [gitlabOAuthServiceProvider]). The server's GitLab login callback
  /// runs the alias-aware sign-in path, so the minted JWT's `sub` is the
  /// CANONICAL user id — a returning user who originally signed up with
  /// GitHub and later linked GitLab lands back in the SAME account. The
  /// outcome shape is identical to the GitHub flow, so the success path
  /// (decode JWT → upsert Account → advance the wizard) is shared
  /// verbatim.
  Future<void> signInWithGitLab() async {
    state = state.copyWith(
      signInStatus: SignInStatus.signingIn,
      signInMessage: null,
      signInGithubLogin: null,
    );
    final service = ref.read(gitlabOAuthServiceProvider);
    final normalized = ApiClient.normalizeBaseUrl(state.baseUrl);
    if (normalized == null) {
      state = state.copyWith(
        signInStatus: SignInStatus.error,
        signInMessage: 'Server URL is invalid — go back and fix it.',
      );
      return;
    }
    final outcome = await service.signIn(serverBaseUrl: normalized);
    switch (outcome.kind) {
      case GitHubOAuthOutcomeKind.success:
        final jwt = outcome.jwt;
        final claims = jwt != null ? JwtClaims.tryDecode(jwt) : null;
        if (jwt == null || claims == null) {
          state = state.copyWith(
            signInStatus: SignInStatus.error,
            signInMessage: 'Server returned an unreadable token. Try again.',
          );
          return;
        }
        final login = claims.login ?? outcome.githubLogin;
        final account = Account(
          userId: claims.sub,
          jwt: jwt,
          refreshToken: outcome.refreshToken,
          login: login,
        );
        await ref.read(accountStoreProvider).upsert(account);
        ref.read(serverConfigProvider.notifier).setBaseUrl(normalized);
        await ref.read(authControllerProvider.notifier).refresh();
        // Re-fetch linked providers + repos + chats with the new JWT so
        // the Home shows GitLab (and GitHub) projects immediately — this
        // is the path that previously needed an app restart before the
        // GitLab repos showed up.
        _refreshAuthDependentData();
        state = state.copyWith(
          currentStep: 2,
          signInStatus: SignInStatus.success,
          jwt: jwt,
          signInGithubLogin: login,
          signInMessage: null,
        );
      case GitHubOAuthOutcomeKind.cancelled:
        state = state.copyWith(
          signInStatus: SignInStatus.cancelled,
          signInMessage: 'Sign-in cancelled. Try again when ready.',
        );
      case GitHubOAuthOutcomeKind.notAllowed:
        // The GitLab login path carries no allow-list, so this branch is
        // unreachable for GitLab today; kept for switch exhaustiveness and
        // forward-compatibility if the server adds one.
        final who = outcome.githubLogin ?? 'this GitLab account';
        state = state.copyWith(
          signInStatus: SignInStatus.notAllowed,
          signInGithubLogin: outcome.githubLogin,
          signInMessage:
              "This server's owner hasn't added $who to the allow-list.",
        );
      case GitHubOAuthOutcomeKind.serverError:
        state = state.copyWith(
          signInStatus: SignInStatus.error,
          signInMessage: outcome.message ?? 'Server rejected sign-in.',
        );
      case GitHubOAuthOutcomeKind.ioError:
        state = state.copyWith(
          signInStatus: SignInStatus.error,
          signInMessage: outcome.message ?? 'Could not start OAuth flow.',
        );
    }
  }
}

final onboardingControllerProvider =
    NotifierProvider<OnboardingController, OnboardingState>(
  OnboardingController.new,
);
