// Tests for [LinkedProvidersController] (Settings → Linked Providers,
// PRD §1.2, T-GL-F4 / T-GL-F10).
//
// The acceptance criteria for T-GL-F10 are exactly three flows:
//
//   1. Initial load returns 1 provider (github).
//   2. After `linkGitlab()` success, refresh returns 2 providers.
//   3. After `unlinkGitlab()`, returns 1.
//
// These are exercised here against in-memory fakes injected via
// Riverpod overrides:
//
//   * [_FakeLinkedProvidersService] extends [LinkedProvidersService]
//     and overrides `list` + `unlinkGitlab` to return / mutate an
//     in-process list of [LinkedProvider]s. The base ctor still wants
//     a `Dio`; we pass a default [Dio] that's never touched (the
//     overrides never call into super, so `_dio` stays inert).
//
//   * [_FakeGitlabLinkService] `implements GitlabLinkService` so we
//     can return canned [LinkResult]s without going through
//     `flutter_web_auth_2`. Captures the `serverBaseUrl` / `jwt` it
//     was called with so the tests can pin the wiring.
//
//   * [_FakeAuthController] is an `AuthController` subclass whose
//     `build()` returns a fixed [Account] (no `accountStoreProvider`
//     plumbing required, no SharedPreferences / secure-storage).
//
// We deliberately do NOT override [serverConfigProvider] — the
// default `kDefaultServerBaseUrl` resolves cleanly and the controller
// only reads `.baseUrl` from it, so leaving the real provider in
// place reduces test surface.
//
// Edge cases we explicitly leave for siblings (out of scope for
// T-GL-F10): the 503 / `unsupported` path → T-GL-F11 against the
// service directly; OAuth-cancellation / malformed-callback parsing →
// T-GL-F12 against the link service directly.

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/core/auth/account.dart';
import 'package:pockethands/core/auth/auth_controller.dart';
import 'package:pockethands/features/settings/linked_providers/gitlab_link_service.dart';
import 'package:pockethands/features/settings/linked_providers/linked_provider.dart';
import 'package:pockethands/features/settings/linked_providers/linked_providers_controller.dart';
import 'package:pockethands/features/settings/linked_providers/linked_providers_service.dart';

const _githubRow = LinkedProvider(kind: 'github', username: 'octocat');
const _gitlabRow = LinkedProvider(kind: 'gitlab', username: 'jlewis-gl');

const _testAccount = Account(
  userId: 'github:111',
  jwt: 'jwt.alpha.beta',
  login: 'octocat',
);

/// In-memory `LinkedProvidersService` — owns the canonical list the
/// controller sees on each `list()` call and removes the gitlab row on
/// `unlinkGitlab()`. Lets each test pre-seed the state and then drive
/// the controller through `link → refresh` and `unlink → refresh`.
class _FakeLinkedProvidersService extends LinkedProvidersService {
  _FakeLinkedProvidersService({List<LinkedProvider>? initial})
      : _providers = List<LinkedProvider>.unmodifiable(
          initial ?? const <LinkedProvider>[_githubRow],
        ),
        super(dio: Dio());

  List<LinkedProvider> _providers;
  int listCalls = 0;
  int unlinkCalls = 0;
  String? lastListBaseUrl;
  String? lastUnlinkBaseUrl;

  /// Allow each test to simulate the post-OAuth server-side state.
  void setProviders(List<LinkedProvider> v) {
    _providers = List<LinkedProvider>.unmodifiable(v);
  }

  @override
  Future<List<LinkedProvider>> list({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    listCalls++;
    lastListBaseUrl = baseUrl;
    return _providers;
  }

  @override
  Future<void> unlinkGitlab({
    required String baseUrl,
    CancelToken? cancelToken,
  }) async {
    unlinkCalls++;
    lastUnlinkBaseUrl = baseUrl;
    _providers = List<LinkedProvider>.unmodifiable(
      _providers.where((p) => p.kind != 'gitlab'),
    );
  }
}

/// Stub `GitlabLinkService` — returns a canned [LinkResult] and
/// records the arguments so the test can pin the JWT wiring.
class _FakeGitlabLinkService implements GitlabLinkService {
  _FakeGitlabLinkService({required this.result});

  LinkResult result;
  int linkCalls = 0;
  String? lastServerBaseUrl;
  String? lastJwt;

  @override
  Duration get authTimeout => kGitlabLinkAuthTimeout;

  @override
  Future<LinkResult> link({
    required String serverBaseUrl,
    required String jwt,
  }) async {
    linkCalls++;
    lastServerBaseUrl = serverBaseUrl;
    lastJwt = jwt;
    return result;
  }
}

/// Stub `AuthController` — returns a fixed [Account] without going
/// through `accountStoreProvider` / SharedPreferences. Overriding the
/// controller (not just `accountStoreProvider`) keeps the test pure
/// Dart with no `flutter_test.TestWidgetsFlutterBinding` plumbing.
class _FakeAuthController extends AuthController {
  _FakeAuthController(this._account);

  final Account? _account;

  @override
  Future<Account?> build() async => _account;
}

ProviderContainer _makeContainer({
  required _FakeLinkedProvidersService service,
  required _FakeGitlabLinkService linkService,
  Account? account = _testAccount,
}) {
  final container = ProviderContainer(
    overrides: [
      linkedProvidersServiceProvider.overrideWithValue(service),
      gitlabLinkServiceProvider.overrideWithValue(linkService),
      authControllerProvider.overrideWith(() => _FakeAuthController(account)),
    ],
  );
  addTearDown(container.dispose);
  return container;
}

void main() {
  group('LinkedProvidersController (T-GL-F10)', () {
    test('initial load returns 1 provider (github)', () async {
      final service = _FakeLinkedProvidersService();
      final linkService = _FakeGitlabLinkService(
        result: const LinkResult.failed('unused-in-this-test'),
      );
      final container =
          _makeContainer(service: service, linkService: linkService);

      final list =
          await container.read(linkedProvidersControllerProvider.future);

      expect(list, hasLength(1));
      expect(list.single.kind, 'github');
      expect(list.single.username, 'octocat');
      expect(service.listCalls, 1,
          reason: 'controller.build() should fetch once on first read');
      // Sanity: the controller should reach the base URL configured in
      // `serverConfigProvider` (default deployment URL).
      expect(service.lastListBaseUrl, isNotNull);
      expect(service.lastListBaseUrl, isNotEmpty);
      // The link service must not have been invoked on a passive read.
      expect(linkService.linkCalls, 0);
    });

    test('after linkGitlab() success, refresh returns 2 providers',
        () async {
      final service = _FakeLinkedProvidersService();
      final linkService = _FakeGitlabLinkService(
        result: const LinkResult.ok('jlewis-gl'),
      );
      final container =
          _makeContainer(service: service, linkService: linkService);

      // Resolve the auth controller's async build so the controller's
      // `ref.read(authControllerProvider).valueOrNull` sees the account
      // (otherwise it would still be AsyncLoading and the link path
      // would short-circuit to `not_signed_in`).
      await container.read(authControllerProvider.future);

      // Resolve the initial 1-provider load.
      final initial =
          await container.read(linkedProvidersControllerProvider.future);
      expect(initial, hasLength(1));
      expect(initial.single.kind, 'github');

      // Simulate the server-side outcome of the OAuth dance: the next
      // `list()` returns both rows (the gitlab key now exists in
      // `provider_tokens.json`).
      service.setProviders(const [_githubRow, _gitlabRow]);

      final notifier =
          container.read(linkedProvidersControllerProvider.notifier);
      final result = await notifier.linkGitlab();

      expect(result, isA<LinkResultOk>());
      expect((result as LinkResultOk).username, 'jlewis-gl');

      // The active account's JWT was threaded through the link service.
      expect(linkService.linkCalls, 1);
      expect(linkService.lastJwt, _testAccount.jwt);
      expect(linkService.lastServerBaseUrl, isNotEmpty);

      // The controller called `refresh()` after `LinkResultOk`, so the
      // service was re-listed and the new state contains 2 rows.
      expect(service.listCalls, 2,
          reason: 'linkGitlab() on .ok must trigger refresh -> list()');

      final after =
          await container.read(linkedProvidersControllerProvider.future);
      expect(after, hasLength(2));
      expect(after.map((p) => p.kind), containsAll(['github', 'gitlab']));
      expect(
        after.firstWhere((p) => p.kind == 'gitlab').username,
        'jlewis-gl',
      );

      // The "linking unsupported" sibling flag is unchanged from default
      // on the happy path — only a 503 reply should flip it.
      expect(container.read(gitlabLinkingUnsupportedProvider), isFalse);
    });

    test('after unlinkGitlab(), returns 1', () async {
      final service = _FakeLinkedProvidersService(
        initial: const [_githubRow, _gitlabRow],
      );
      final linkService = _FakeGitlabLinkService(
        result: const LinkResult.failed('unused-in-this-test'),
      );
      final container =
          _makeContainer(service: service, linkService: linkService);

      // Initial load: 2 rows (github + gitlab).
      final initial =
          await container.read(linkedProvidersControllerProvider.future);
      expect(initial, hasLength(2));
      expect(initial.map((p) => p.kind), containsAll(['github', 'gitlab']));

      final notifier =
          container.read(linkedProvidersControllerProvider.notifier);
      await notifier.unlinkGitlab();

      expect(service.unlinkCalls, 1);
      expect(service.lastUnlinkBaseUrl, isNotEmpty);
      // `unlinkGitlab` must `refresh()` so the post-delete list is
      // visible to listeners without a manual reload.
      expect(service.listCalls, 2,
          reason: 'unlinkGitlab() must trigger refresh -> list()');

      final after =
          await container.read(linkedProvidersControllerProvider.future);
      expect(after, hasLength(1));
      expect(after.single.kind, 'github');
      expect(after.single.username, 'octocat');
      // Sibling "unsupported" flag stays at its default for a normal
      // unlink path (a 503 -> `unsupported` reply is covered separately
      // by T-GL-F11 at the service layer).
      expect(container.read(gitlabLinkingUnsupportedProvider), isFalse);
      expect(linkService.linkCalls, 0);
    });
  });
}
