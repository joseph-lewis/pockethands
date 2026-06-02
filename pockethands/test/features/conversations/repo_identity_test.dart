// Unit + provider tests for the conversation → `repo_key` identity derivation
// (GOCODE_NOTIFY_ENHANCEMENT PRD §2.5 / §5.3 / T-A7 follow-up).
//
// Mirrors the CLI's `repo_key.ts` test contract: SSH ↔ HTTPS clone forms of one
// repo MUST normalise to the same string and therefore the same key. Also
// covers the provider host mapping, the blank/no-repo → null fallback, and the
// `conversationRepoIdentityProvider` match-by-id + graceful-failure behaviour.

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pockethands/core/server/server_config.dart';
import 'package:pockethands/features/conversations/repo_identity.dart';
import 'package:pockethands/features/projects/app_conversation.dart';
import 'package:pockethands/features/projects/app_conversations_service.dart';

class _FakeConversationsService extends AppConversationsService {
  _FakeConversationsService(this.result) : super(dio: Dio());

  final AppConversationsResult result;
  int calls = 0;

  @override
  Future<AppConversationsResult> search({
    required String baseUrl,
    String? selectedRepository,
    String? sandboxId,
    String? titleContains,
    List<String>? statusIn,
    int? limit,
    CancelToken? cancelToken,
  }) async {
    calls++;
    return result;
  }
}

void main() {
  group('normalizeRemoteUrl', () {
    test('SSH (SCP), HTTPS and bare forms normalise identically', () {
      const expected = 'github.com/octo/app';
      expect(normalizeRemoteUrl('git@github.com:octo/app.git'), expected);
      expect(normalizeRemoteUrl('https://github.com/octo/app.git'), expected);
      expect(normalizeRemoteUrl('https://user@github.com/octo/app'), expected);
      expect(normalizeRemoteUrl('ssh://git@github.com:22/octo/app.git'),
          expected);
      expect(normalizeRemoteUrl('github.com/octo/app/'), expected);
      expect(normalizeRemoteUrl('GitHub.com/Octo/App'), expected);
    });

    test('empty input → empty string', () {
      expect(normalizeRemoteUrl(''), '');
      expect(normalizeRemoteUrl('   '), '');
    });
  });

  group('repoKeyFromNormalized', () {
    test('is a deterministic 16-hex-char prefix', () {
      final k = repoKeyFromNormalized('github.com/octo/app');
      expect(k.length, 16);
      expect(RegExp(r'^[0-9a-f]{16}$').hasMatch(k), isTrue);
      // Stable across calls.
      expect(repoKeyFromNormalized('github.com/octo/app'), k);
    });

    test('SSH and HTTPS clone forms of one repo share a key', () {
      final ssh = repoKeyFromNormalized(
          normalizeRemoteUrl('git@github.com:octo/app.git'));
      final https = repoKeyFromNormalized(
          normalizeRemoteUrl('https://github.com/octo/app'));
      expect(ssh, https);
    });
  });

  group('deriveRepoIdentityFromSelected', () {
    test('GitHub repo derives the canonical key + label', () {
      final id = deriveRepoIdentityFromSelected(selectedRepository: 'octo/app');
      expect(id, isNotNull);
      expect(id!.repoFullName, 'octo/app');
      expect(id.repoLabel, 'octo/app');
      expect(id.gitProvider, 'github');
      expect(id.repoKey, repoKeyFromNormalized('github.com/octo/app'));
    });

    test('provider host mapping changes the key', () {
      final gh =
          deriveRepoIdentityFromSelected(selectedRepository: 'octo/app');
      final gl = deriveRepoIdentityFromSelected(
          selectedRepository: 'octo/app', gitProvider: 'gitlab');
      expect(gl, isNotNull);
      expect(gl!.repoKey, repoKeyFromNormalized('gitlab.com/octo/app'));
      expect(gl.repoKey, isNot(gh!.repoKey));
    });

    test('unknown/blank provider falls back to github', () {
      final blank = deriveRepoIdentityFromSelected(
          selectedRepository: 'octo/app', gitProvider: '  ');
      expect(blank!.repoKey, repoKeyFromNormalized('github.com/octo/app'));
    });

    test('null/blank repository → null (chip uses global settings)', () {
      expect(deriveRepoIdentityFromSelected(selectedRepository: null), isNull);
      expect(deriveRepoIdentityFromSelected(selectedRepository: '  '), isNull);
    });
  });

  group('conversationRepoIdentityProvider', () {
    ProviderContainer harness(AppConversationsResult result) {
      return ProviderContainer(
        overrides: [
          serverConfigProvider.overrideWith(() => _StubServerConfig()),
          appConversationsServiceProvider
              .overrideWithValue(_FakeConversationsService(result)),
        ],
      );
    }

    test('matches the conversation by id and derives its identity', () async {
      final container = harness(const AppConversationsOk([
        AppConversation(id: 'other', title: 'x', selectedRepository: 'a/b'),
        AppConversation(
            id: 'c1', title: 'mine', selectedRepository: 'octo/app'),
      ]));
      addTearDown(container.dispose);

      final id = await container
          .read(conversationRepoIdentityProvider('c1').future);
      expect(id, isNotNull);
      expect(id!.repoFullName, 'octo/app');
      expect(id.repoKey, repoKeyFromNormalized('github.com/octo/app'));
    });

    test('no matching id → null', () async {
      final container = harness(const AppConversationsOk([
        AppConversation(id: 'other', title: 'x', selectedRepository: 'a/b'),
      ]));
      addTearDown(container.dispose);

      final id = await container
          .read(conversationRepoIdentityProvider('c1').future);
      expect(id, isNull);
    });

    test('matching id but no repo → null (global fallback)', () async {
      final container = harness(const AppConversationsOk([
        AppConversation(id: 'c1', title: 'mine'),
      ]));
      addTearDown(container.dispose);

      final id = await container
          .read(conversationRepoIdentityProvider('c1').future);
      expect(id, isNull);
    });

    test('unauthorized / error → null (never throws)', () async {
      final c1 = harness(const AppConversationsUnauthorized());
      addTearDown(c1.dispose);
      expect(
          await c1.read(conversationRepoIdentityProvider('c1').future), isNull);

      final c2 = harness(const AppConversationsError('boom'));
      addTearDown(c2.dispose);
      expect(
          await c2.read(conversationRepoIdentityProvider('c1').future), isNull);
    });
  });
}

class _StubServerConfig extends ServerConfigController {
  @override
  ServerConfig build() => const ServerConfig(baseUrl: 'https://example.test');
}
