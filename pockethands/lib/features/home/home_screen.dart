// HomeScreen — the post-onboarding landing surface (PRD §7.1).
//
// What this iteration ships:
//   - App bar: "PocketHands" title, server status pill (a leading dot
//     that's green when the configured server replied 2xx/401/403 to
//     the last reachability probe, red when unreachable, amber while
//     probing), and a trailing avatar built from the active account's
//     GitHub numeric user id (`https://avatars.githubusercontent.com/u/<id>`).
//   - Empty-state body: a friendly "no chats yet" placeholder. The
//     projects list, chat list, FAB, and side drawer described in
//     PRD §7.1 are future tracker items — this task is explicitly
//     scoped to the empty state + app bar.
//
// Deliberate scope cuts (NOT in this task):
//   - Tapping the pill → ServerConfigScreen (route doesn't exist yet).
//   - Active runs banner (M5 task).
//   - Recent chats list (M3 task).
//   - FAB / drawer (later tasks).
//   - Avatar fallback to GitHub handle (still rendered as initials when
//     the network image fails to load — this avoids a runtime exception
//     on slow connections without pulling in the wider account-switcher
//     UI yet).

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/api/api_client.dart';
import '../../core/auth/account.dart';
import '../../core/auth/auth_controller.dart';
import '../../core/server/server_config.dart';
import '../onboarding/first_sign_in_banner.dart';
import '../projects/project_list_screen.dart';
import '../settings/agent_config_sync/agent_config_sync_screen.dart';
import '../settings/knowledge_health/knowledge_health_screen.dart';
import '../settings/llm_profiles/llm_profiles_screen.dart';
import '../settings/mcp_catalog/mcp_catalog_screen.dart';

/// How often the status pill re-probes the server while the home
/// screen is foregrounded. Lightweight (a single GET) — kept long
/// enough to avoid burning Tailscale bandwidth.
const Duration kServerPillProbeInterval = Duration(seconds: 30);

enum ServerStatus { unknown, probing, reachable, unreachable }

@immutable
class ServerStatusState {
  const ServerStatusState({required this.status, this.message});
  final ServerStatus status;
  final String? message;

  ServerStatusState withStatus(ServerStatus s, {String? msg}) =>
      ServerStatusState(status: s, message: msg);
}

/// Polls the configured server and emits the current reachability
/// status. Kept in a Notifier so widget tests can override the probe
/// behaviour by swapping out `apiClientProvider`.
class ServerStatusController extends Notifier<ServerStatusState> {
  Timer? _timer;

  @override
  ServerStatusState build() {
    // Probe once on mount and again on every interval tick. Cancel the
    // timer when the provider is disposed (e.g. home screen popped or
    // the user signed out and the router rebuilt the tree).
    ref.onDispose(() {
      _timer?.cancel();
      _timer = null;
    });
    // Re-probe whenever the base URL changes (the onboarding wizard
    // updates `serverConfigProvider` after a successful sign-in).
    ref.listen<ServerConfig>(serverConfigProvider, (_, _) {
      _kickProbe();
    });
    _kickProbe();
    _timer = Timer.periodic(kServerPillProbeInterval, (_) => _kickProbe());
    return const ServerStatusState(status: ServerStatus.unknown);
  }

  void _kickProbe() {
    unawaited(probe());
  }

  Future<void> probe() async {
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    state = const ServerStatusState(status: ServerStatus.probing);
    final result = await ref.read(apiClientProvider).pingServer(baseUrl);
    state = ServerStatusState(
      status: result.ok ? ServerStatus.reachable : ServerStatus.unreachable,
      message: result.message,
    );
  }
}

final serverStatusControllerProvider =
    NotifierProvider<ServerStatusController, ServerStatusState>(
  ServerStatusController.new,
);

/// Strip the `github:` prefix off a `user_id` and return just the
/// numeric portion (PRD §3.6: `user_id = "github:<numeric_user_id>"`).
/// Returns `null` if the input doesn't match the expected shape — the
/// caller falls back to a non-image avatar in that case.
String? githubNumericIdFromUserId(String userId) {
  const prefix = 'github:';
  if (!userId.startsWith(prefix)) return null;
  final id = userId.substring(prefix.length);
  if (id.isEmpty) return null;
  // GitHub user IDs are positive integers; reject anything else so a
  // future auth provider that mints non-GitHub ids doesn't accidentally
  // hit avatars.githubusercontent.com.
  if (int.tryParse(id) == null) return null;
  return id;
}

/// Builds `https://avatars.githubusercontent.com/u/<id>?s=80` — the
/// "small" avatar variant. Returns `null` for non-GitHub user ids so
/// the caller falls back to initials.
String? githubAvatarUrl(String userId, {int size = 80}) {
  final id = githubNumericIdFromUserId(userId);
  if (id == null) return null;
  return 'https://avatars.githubusercontent.com/u/$id?s=$size';
}

class HomeScreen extends ConsumerWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final auth = ref.watch(authControllerProvider);
    final account = auth.valueOrNull;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: Row(
          children: [
            const SizedBox(width: 16),
            const ServerStatusPill(),
            const SizedBox(width: 12),
            // Wrap the title so it yields width to the pill + actions on a
            // tight app bar (RenderFlex "OVERFLOWED BY 1" on the
            // Medium_Phone_API_34 viewport — E2E QA finding W1). Flexible
            // lets the Text shrink and ellipsize instead of overflowing.
            Flexible(
              child: Text(
                'PocketHands',
                style: Theme.of(context).textTheme.titleLarge,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        actions: [
          // Minimal entry point into ProjectListScreen — the full
          // "Pick a project" FAB / drawer surface described in
          // PRD §7.1 lands in a later tracker task. Until then this
          // icon keeps the new screen reachable from the home.
          IconButton(
            tooltip: 'Projects',
            icon: const Icon(Icons.folder_outlined),
            onPressed: () => context.goNamed(ProjectListScreen.routeName),
          ),
          IconButton(
            tooltip: 'LLM Profiles',
            icon: const Icon(Icons.tune),
            onPressed: () => context.goNamed(LlmProfilesScreen.routeName),
          ),
          // T-AP-D3 (PRD §7) — Agent Config Sync entry. Until a full
          // Settings drawer/sidebar lands, the screen is reached via
          // a sibling icon in the app bar (same pattern as LLM
          // Profiles above). The icon + tooltip mirror the PRD's
          // ListTile spec (Icons.sync + "Agent Config Sync").
          IconButton(
            tooltip: 'Agent Config Sync',
            icon: const Icon(Icons.sync),
            onPressed: () => context.goNamed(AgentConfigSyncScreen.routeName),
          ),
          // T-AP-G8 (PRD §10) — Knowledge Store Health tile in
          // Settings. Placed between Agent Config Sync and MCP Catalog
          // per the PRD's "between MCP Catalog and Agent Config Sync"
          // placement; same app-bar IconButton pattern as its siblings
          // until a full Settings drawer lands.
          IconButton(
            tooltip: 'Knowledge Store Health',
            icon: const Icon(Icons.health_and_safety_outlined),
            onPressed: () =>
                context.goNamed(KnowledgeHealthScreen.routeName),
          ),
          // T-AP-G5 (PRD §10) — server-managed MCP catalog. Sibling
          // of the per-user "MCP Servers" entry; until the Settings
          // drawer lands the screen is reached via an app-bar icon
          // (same pattern as Agent Config Sync above).
          IconButton(
            tooltip: 'MCP Catalog',
            icon: const Icon(Icons.inventory_2_outlined),
            onPressed: () => context.goNamed(McpCatalogScreen.routeName),
          ),
          if (account != null)
            Padding(
              padding: const EdgeInsets.only(right: 12),
              child: ActiveAccountAvatar(account: account),
            ),
        ],
      ),
      // T-AP2-FL6 (PRD §6.1): the non-blocking first-sign-in banner
      // sits at the top of the conversation list. It collapses to
      // nothing once dismissed / decayed / after a first MCP opt-in,
      // so it can be included unconditionally above the body.
      body: const Column(
        children: [
          FirstSignInBanner(),
          Expanded(child: _HomeEmptyState()),
        ],
      ),
    );
  }
}

class ServerStatusPill extends ConsumerWidget {
  const ServerStatusPill({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(serverStatusControllerProvider);
    final baseUrl = ref.watch(serverConfigProvider).baseUrl;
    final host = Uri.tryParse(baseUrl)?.host ?? baseUrl;

    final (Color dotColor, String label, Color labelColor) =
        _pillVisuals(state.status, Theme.of(context).colorScheme);

    return Semantics(
      label: 'Server status: $label ($host)',
      button: false,
      child: Tooltip(
        message: state.message != null ? '$label — ${state.message}' : label,
        child: Container(
          padding:
              const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
          decoration: BoxDecoration(
            color:
                Theme.of(context).colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 8,
                height: 8,
                decoration: BoxDecoration(
                  color: dotColor,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                label,
                style: Theme.of(context)
                    .textTheme
                    .labelSmall
                    ?.copyWith(color: labelColor),
              ),
            ],
          ),
        ),
      ),
    );
  }

  (Color, String, Color) _pillVisuals(
      ServerStatus status, ColorScheme scheme) {
    switch (status) {
      case ServerStatus.reachable:
        return (Colors.green, 'Online', scheme.onSurface);
      case ServerStatus.probing:
        return (Colors.amber, 'Checking…', scheme.onSurfaceVariant);
      case ServerStatus.unreachable:
        return (scheme.error, 'Offline', scheme.error);
      case ServerStatus.unknown:
        return (scheme.outline, 'Unknown', scheme.onSurfaceVariant);
    }
  }
}

class ActiveAccountAvatar extends StatelessWidget {
  const ActiveAccountAvatar({super.key, required this.account});

  final Account account;

  @override
  Widget build(BuildContext context) {
    final url = githubAvatarUrl(account.userId);
    final initials = _initialsFor(account);
    final scheme = Theme.of(context).colorScheme;
    return Semantics(
      label: account.login != null
          ? 'Active account: @${account.login}'
          : 'Active account: ${account.userId}',
      button: false,
      child: CircleAvatar(
        radius: 16,
        backgroundColor: scheme.primaryContainer,
        foregroundImage: url != null ? NetworkImage(url) : null,
        // Silently fall back to the initials child if the network
        // image can't load (offline, 404, or — crucially — flutter_test
        // returning HTTP 400 for every request). Without this handler
        // a failed image load is reported as an unhandled exception
        // and surfaces as a test failure even though the UI is correct.
        onForegroundImageError: (_, _) {},
        // Renders when the network image fails or while it's loading.
        child: Text(
          initials,
          style: TextStyle(
            color: scheme.onPrimaryContainer,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }

  String _initialsFor(Account account) {
    final login = account.login;
    if (login != null && login.isNotEmpty) {
      return login.substring(0, 1).toUpperCase();
    }
    // Fall back to the first character of the numeric id.
    final numeric = githubNumericIdFromUserId(account.userId);
    if (numeric != null && numeric.isNotEmpty) {
      return numeric.substring(0, 1);
    }
    return '?';
  }
}

class _HomeEmptyState extends StatelessWidget {
  const _HomeEmptyState();

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Icon(
              Icons.chat_bubble_outline,
              size: 64,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(height: 16),
            Text(
              'No chats yet',
              style: text.titleMedium,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            Text(
              'Pick a project to start your first conversation. '
              "Active runs will appear here once you've kicked something off.",
              style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}
