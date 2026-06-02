// HomeGreetingCard — the "start of session" greeting header
// (GOCODE_HOME_UX §2.3).
//
// Renders a compact, decorative (no tap target) card at the top of the
// home work area:
//
//   Good morning, @octocat ☀️
//   3 chats active  ·  5 projects
//
// - The greeting word is chosen from `DateTime.now().hour` buckets
//   (§2.3): 5–11 → morning ☀️, 12–17 → afternoon 🌤️, 18–4 → evening 🌙.
//   Both are pure functions so they're unit-testable without a clock.
// - The handle comes from the active account's `login`.
// - "N chats active" counts conversations whose status is `running` or
//   `awaitingInput`; "M projects" is the total repo count. Both are read
//   from the SAME family providers (built via the same value-equal query
//   objects) that `HomeBody` already watches, so this adds no extra
//   network fetch — it shares the cached results.
//
// Because the card recomputes the greeting and re-reads the counts on
// every build, it "updates on each page visit" (§2.3 / tracker): when the
// user navigates away and back, `HomeScreen` rebuilds and the hour bucket
// + live counts refresh.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/auth/auth_controller.dart';
import '../../core/server/server_config.dart';
import '../projects/app_conversation.dart';
import '../projects/app_conversations_service.dart';
import '../projects/git_repositories_service.dart';
import '../projects/repository.dart';
import 'home_body.dart';

/// The greeting word for a 24-hour clock hour, per GOCODE_HOME_UX §2.3:
///   - 5–11  → "Good morning"
///   - 12–17 → "Good afternoon"
///   - 18–4  → "Good evening"  (covers 18–23 and 0–4)
String greetingForHour(int hour) {
  if (hour >= 5 && hour <= 11) return 'Good morning';
  if (hour >= 12 && hour <= 17) return 'Good afternoon';
  return 'Good evening';
}

/// The emoji paired with [greetingForHour] for the same hour buckets.
String greetingEmojiForHour(int hour) {
  if (hour >= 5 && hour <= 11) return '☀️';
  if (hour >= 12 && hour <= 17) return '🌤️';
  return '🌙';
}

/// Count of conversations the user would consider "active" right now —
/// agents that are working (`running`) or waiting on the user
/// (`awaitingInput`). Other statuses (idle/paused/done/error/unknown) are
/// not "active" for the greeting's purposes (§2.3).
int activeChatCount(Iterable<AppConversation> chats) {
  var n = 0;
  for (final c in chats) {
    if (c.status == AppConversationStatus.running ||
        c.status == AppConversationStatus.awaitingInput) {
      n++;
    }
  }
  return n;
}

/// The greeting header card. Self-contained: watches the active account
/// and the home chat/repo providers itself, so callers just drop in a
/// `const HomeGreetingCard()`.
class HomeGreetingCard extends ConsumerWidget {
  const HomeGreetingCard({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final account = ref.watch(authControllerProvider).valueOrNull;
    // Reached only when signed in (the router redirects signed-out users
    // to onboarding), but guard anyway so a transient null collapses to
    // nothing rather than rendering a handle-less card.
    if (account == null) return const SizedBox.shrink();

    final baseUrl = ref.watch(serverConfigProvider).baseUrl;

    // SAME query objects HomeBody builds → same cached provider instance.
    final chatsAsync = ref.watch(
      appConversationsSearchProvider(
        AppConversationsQuery(baseUrl: baseUrl, limit: kHomeRecentChatsLimit),
      ),
    );
    final reposAsync = ref.watch(
      gitRepositoriesAllProvidersSearchProvider(
        GitRepositoriesAllProvidersQuery(
          baseUrl: baseUrl,
          providers: homeLinkedProviderKinds(ref),
        ),
      ),
    );

    final chats = switch (chatsAsync.valueOrNull) {
      final AppConversationsOk ok => ok.items,
      _ => const <AppConversation>[],
    };
    final repos = switch (reposAsync.valueOrNull) {
      final GitRepositoriesOk ok => ok.items,
      _ => const <Repository>[],
    };

    final active = activeChatCount(chats);
    final projectCount = repos.length;

    final hour = DateTime.now().hour;
    final greeting = greetingForHour(hour);
    final emoji = greetingEmojiForHour(hour);
    final login = account.login;
    final headline =
        login != null && login.isNotEmpty
            ? '$greeting, @$login $emoji'
            : '$greeting $emoji';

    final subline = '${_count(active, 'chat')} active'
        '  ·  ${_count(projectCount, 'project')}';

    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;

    return Semantics(
      container: true,
      label: '$headline. $subline',
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 4),
        child: Container(
          key: const ValueKey('home-greeting-card'),
          constraints: const BoxConstraints(minHeight: 72),
          width: double.infinity,
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: BoxDecoration(
            color: scheme.primaryContainer,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                headline,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: text.titleMedium?.copyWith(
                  color: scheme.onPrimaryContainer,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                subline,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: text.bodyMedium?.copyWith(
                  color: scheme.onPrimaryContainer.withValues(alpha: 0.85),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// "1 chat" / "3 chats" — simple count + singular/plural noun.
  static String _count(int n, String noun) => '$n $noun${n == 1 ? '' : 's'}';
}
