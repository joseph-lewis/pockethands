// HomeScreen — the post-onboarding landing surface (PRD §7.1).
//
// What this iteration ships:
//   - App bar: "GoCode" title, server status pill (a leading dot
//     that's green when the configured server replied 2xx/401/403 to
//     the last reachability probe, red when unreachable, amber while
//     probing), and a trailing avatar built from the active account's
//     GitHub numeric user id (`https://avatars.githubusercontent.com/u/<id>`).
//   - Body: the "resume your work" two-pane layout (see `home_body.dart`)
//     — recent chats across all projects on top (~50% height, hidden
//     when there are no chats) and the project list below, sorted by
//     most-recently-worked-in. Falls back to a friendly "browse
//     projects" empty state when the user has neither chats nor repos.
//
// Deliberate scope cuts (NOT in this file):
//   - Tapping the pill → ServerConfigScreen (route doesn't exist yet).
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
import '../../core/connectivity/connectivity_controller.dart';
import '../../core/server/server_config.dart';
import '../../core/widgets/gocode_wordmark.dart';
import '../../services/push_permission_banner.dart';
import '../active_runs/active_runs_screen.dart';
import '../conversations/new_chat/new_chat_picker_screen.dart';
import '../projects/project_list_screen.dart';
import '../settings/settings_hub/settings_hub_screen.dart';
import 'home_body.dart';
import 'home_greeting_card.dart';
import 'home_new_chat_button.dart';
import 'home_search_bar.dart';
import 'notify_home_affordance.dart';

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

/// The combined connection state painted by [ServerStatusPill] (PRD §5 T-C8b).
/// Folds the device-level link signal ([ConnectivityStatus]) and the server
/// reachability probe ([ServerStatus]) into a single tri-state:
///   - [onlineReachable] → GREEN: a link is up AND the server answered.
///   - [onlineUnreachable] → AMBER: a link is (or is presumed) up but the
///     server isn't confirmed reachable yet — still probing, never probed, or
///     the probe failed.
///   - [offline] → RED: the device has no network link at all (airplane mode /
///     no wifi+data).
enum ConnectionStatus { onlineReachable, onlineUnreachable, offline }

/// Pure tri-state truth table (PRD §5 T-C8b). The device [connectivity] signal
/// wins whenever it has CONFIRMED there is no link — that's the fast
/// airplane-mode signal that flips the dot RED within ~1s without waiting on
/// the (up-to-30s-stale) server probe. Otherwise a reachable server is GREEN,
/// and everything else (probing / unknown / unreachable, under a live or
/// not-yet-probed link) is AMBER. [ConnectivityStatus.unknown] is treated as
/// "presumed online" (see [ConnectivityStatusX.isOffline]) so the dot never
/// flashes RED before the first connectivity probe resolves.
ConnectionStatus deriveConnectionStatus(
  ConnectivityStatus connectivity,
  ServerStatus server,
) {
  if (connectivity.isOffline) return ConnectionStatus.offline;
  if (server == ServerStatus.reachable) {
    return ConnectionStatus.onlineReachable;
  }
  return ConnectionStatus.onlineUnreachable;
}

/// Derived tri-state the status pill watches. Recomputes whenever either the
/// device connectivity or the server reachability changes.
final connectionStatusProvider = Provider<ConnectionStatus>((ref) {
  final connectivity = ref.watch(connectivityControllerProvider);
  final server = ref.watch(serverStatusControllerProvider).status;
  return deriveConnectionStatus(connectivity, server);
});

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

/// The persistent tabbed shell that hosts the four top-level destinations
/// (Home / Projects / Autopilot / Settings) behind a single Material 3
/// [NavigationBar].
///
/// GOCODE_HOME_UX §2.4 originally specified an `IndexedStack`-based tab shell
/// ("the body swaps between the tab contents… use IndexedStack so the Home
/// body's scroll position is preserved"). The first implementation diverged to
/// `context.pushNamed(...)` for each destination, which (a) grew the navigation
/// stack on every tap, (b) always highlighted "Home" in the bar regardless of
/// where you were, and (c) showed a back arrow on each destination. This shell
/// restores the intended behaviour:
///
///   - Tapping a destination SWAPS the visible tab in place (no page push, no
///     growing stack). The selected tab highlights correctly.
///   - The four tabs live in an [IndexedStack], so each tab keeps its scroll
///     position + loaded state when you switch away and back.
///   - The [NavigationBar] is hosted HERE, on the `/` route only. ChatScreen,
///     ProjectDetail, and every other detail page remain SEPARATE full-screen
///     routes pushed on top of this shell — so the nav bar is HIDDEN on the
///     chat page (the user gets the full screen for the conversation), exactly
///     as required. The device back button from a pushed page returns to the
///     shell with its previously-selected tab intact.
class HomeShell extends ConsumerStatefulWidget {
  const HomeShell({super.key});

  @override
  ConsumerState<HomeShell> createState() => _HomeShellState();
}

class _HomeShellState extends ConsumerState<HomeShell> {
  /// Currently-visible tab. 0 = Home, 1 = Projects, 2 = Autopilot, 3 = Settings.
  int _index = 0;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      // No AppBar here — each tab body provides its own (HomeTab, Projects,
      // ActiveRuns and SettingsHub are full screens with their own AppBars).
      // IndexedStack keeps all four alive so switching tabs preserves each
      // tab's scroll position + already-loaded data (GOCODE_HOME_UX §2.4).
      body: IndexedStack(
        index: _index,
        children: const [
          HomeTab(),
          ProjectListScreen(embeddedInShell: true),
          ActiveRunsScreen(embeddedInShell: true),
          SettingsHubScreen(embeddedInShell: true),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        key: const ValueKey('home-nav-bar'),
        selectedIndex: _index,
        onDestinationSelected: (index) {
          if (index == _index) return; // re-tapping the active tab is a no-op.
          setState(() => _index = index);
        },
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.home_outlined),
            selectedIcon: Icon(Icons.home),
            label: 'Home',
          ),
          NavigationDestination(
            icon: Icon(Icons.folder_outlined),
            selectedIcon: Icon(Icons.folder),
            label: 'Projects',
          ),
          NavigationDestination(
            icon: Icon(Icons.smart_toy_outlined),
            selectedIcon: Icon(Icons.smart_toy),
            label: 'Autopilot',
          ),
          NavigationDestination(
            icon: Icon(Icons.settings_outlined),
            selectedIcon: Icon(Icons.settings),
            label: 'Settings',
          ),
        ],
      ),
    );
  }
}

/// Backwards-compatible alias. `HomeScreen` used to BE the home surface
/// (AppBar + body + its own bottom NavigationBar). It is now the **Home tab**
/// content only — the bottom nav moved up to [HomeShell]. Kept as a named
/// widget (rather than deleted) because tests + the `/` route history reference
/// `HomeScreen`; new code should mount [HomeShell] (the `/` route does).
class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});

  @override
  Widget build(BuildContext context) => const HomeShell();
}

/// The Home tab body: the "resume your work" surface (recent chats + greeting +
/// search + new-chat). Formerly the whole `HomeScreen`; the bottom nav was
/// lifted out into [HomeShell] so it can persist across all four tabs.
class HomeTab extends ConsumerWidget {
  const HomeTab({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final auth = ref.watch(authControllerProvider);
    final account = auth.valueOrNull;
    return Scaffold(
      appBar: AppBar(
        // Phase 0 of POCKETHANDS_NAV_OVERHAUL.md — reduced the AppBar to
        // a max of 4 items so the title is no longer crushed into an
        // ellipsis on 360dp viewports (QA finding W1 was technically
        // "fixed" by adding Flexible+ellipsis, but the visible result
        // was still "Pock…ands" with a debug overflow stripe painted
        // across it because the actions row was still too wide).
        //
        // New layout:
        //   leading: compact status pill (just the colored dot, ~24dp)
        //   title: "GoCode" — never ellipsized
        //   actions: [Projects, Settings, Avatar]  (max 4 incl. account)
        //
        // The four removed icons (LLM Profiles, Agent Config Sync,
        // Knowledge Store Health, MCP Catalog) now live one tap deeper
        // behind the gear icon in `/settings` (SettingsHubScreen). Ralph
        // builds the proper grouped Settings hub on top of that
        // placeholder in this PRD's Phase 1–3.
        leading: const Padding(
          padding: EdgeInsets.only(left: 12),
          child: Center(child: ServerStatusPill(compact: true)),
        ),
        leadingWidth: 48,
        // Brand wordmark image (the `> GoCode|` lockup) instead of plain
        // text — rendered via the global `GoCodeWordmark` widget so the
        // logo can be swapped in one place. Never ellipsized.
        title: const GoCodeWordmark(height: 26),
        actions: [
          // GOCODE_NOTIFY_ENHANCEMENT §5.1 (T-A6): a subtle "Notify" chip that
          // deep-links to the Notify settings screen — shown ONLY once the
          // user has ≥1 connected agent (it self-hides otherwise, so it never
          // crowds the bar before there's anything to manage).
          const Padding(
            padding: EdgeInsets.only(right: 4),
            child: Center(child: NotifyHomeChip()),
          ),
          // GOCODE_HOME_UX §2.2/§2.4: the Projects IconButton moved out of
          // the AppBar and into the bottom NavigationBar below. Settings
          // stays here (one tap to settings is still good) alongside the
          // avatar.
          IconButton(
            tooltip: 'Settings',
            icon: const Icon(Icons.settings_outlined),
            onPressed: () => context.pushNamed(SettingsHubScreen.routeName),
          ),
          if (account != null)
            Padding(
              padding: const EdgeInsets.only(right: 12, left: 4),
              child: ActiveAccountAvatar(account: account),
            ),
        ],
      ),
      // T-AP2-FL6 (PRD §6.1): the non-blocking first-sign-in banner
      // sits at the top of the conversation list. It collapses to
      // nothing once dismissed / decayed / after a first MCP opt-in,
      // so it can be included unconditionally above the body.
      // The "resume your work" home: recent chats across all projects on
      // top (~50%, hidden when there are none) and the project list
      // below. See `home_body.dart`.
      //
      // UX fix batch 2026-06-04: the first-sign-in "Want to use Obsidian,
      // Sentinel, or test apps in a browser? Tap Settings → Global MCPs" nudge
      // was REMOVED from the home body — it added clutter at the top of the
      // list and the same MCP opt-in is discoverable from Settings → Global
      // MCPs directly. The FirstSignInBanner widget + its controller still
      // exist (global_mcps_screen still calls markMcpOptedIn()), but nothing
      // mounts the banner anymore so it never renders.
      body: Column(
        children: [
          // Phase 7: "notifications are off, tap to enable" nudge,
          // shown only after a sign-in whose POST_NOTIFICATIONS prompt
          // was denied. Collapses to nothing otherwise, so it sits
          // unconditionally beneath the first-sign-in banner.
          const PushPermissionBanner(),
          // GOCODE_NOTIFY_ENHANCEMENT §5.1 (T-A6): the "set up phone
          // notifications" funnel card — shown ONLY when the user has 0
          // connected agents (collapses to nothing once paired, or while the
          // count is still loading/errored). Mirrors PushPermissionBanner's
          // self-hiding MaterialBanner style.
          const NotifyHomeSetupCard(),
          // GOCODE_HOME_UX §2.3: the "start of session" greeting header —
          // time-of-day greeting + active chat / project counts. Sits
          // above the work area and recomputes on each visit. Decorative
          // (no tap target); self-hides while signed out.
          const HomeGreetingCard(),
          // GOCODE_HOME_UX §2.7: the Ralph status strip sits between the
          // greeting card and the "Recent chats" section. It tracks the
          // most-recently-active chat's loop and self-hides (zero height)
          // whenever no loop is running — so it only takes vertical space
          // while a Ralph loop is actually live.
          const HomeRalphStrip(),
          // GOCODE_HOME_UX §3.1: the search bar — pinned here in the screen
          // chrome (above the scrollable body) so it stays put while results
          // scroll. Typing publishes to `homeSearchQueryProvider`, which
          // HomeBody watches to swap in the locally fuzzy-filtered results.
          const HomeSearchBar(),
          // GOCODE_CHAT_HOME_UX §2.4 + §2.5: the "New chat" primary action —
          // pinned here in the screen chrome, directly below the search bar
          // and above the recent-chats list (HomeBody). Tapping it pushes the
          // new-chat picker page (§2.5) so the back button returns to Home.
          HomeNewChatButton(
            onPressed: () =>
                context.pushNamed(NewChatPickerScreen.routeName),
          ),
          const Expanded(child: HomeBody()),
        ],
      ),
      // NOTE: the bottom NavigationBar formerly lived here. It now lives in
      // [HomeShell] so it persists across all four tabs (Home / Projects /
      // Autopilot / Settings) instead of pushing each as a new page.
    );
  }
}

class ServerStatusPill extends ConsumerWidget {
  const ServerStatusPill({super.key, this.compact = false});

  /// When true, render a dot-only ~20×20 variant (the "Online" label
  /// stays in the Tooltip + Semantics for accessibility). Used in the
  /// Home AppBar's title row where horizontal space is at a premium —
  /// see Phase 0 of POCKETHANDS_NAV_OVERHAUL.md.
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(serverStatusControllerProvider);
    final connection = ref.watch(connectionStatusProvider);
    final baseUrl = ref.watch(serverConfigProvider).baseUrl;
    final host = Uri.tryParse(baseUrl)?.host ?? baseUrl;

    final (Color dotColor, String label, Color labelColor) = _pillVisuals(
      connection,
      state.status,
      Theme.of(context).colorScheme,
    );

    final tooltip = state.message != null ? '$label — ${state.message}' : label;
    final semanticsLabel = 'Server status: $label ($host)';

    if (compact) {
      return Semantics(
        label: semanticsLabel,
        button: false,
        child: Tooltip(
          message: tooltip,
          child: SizedBox(
            width: 24,
            height: 24,
            child: Center(
              child: Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  color: dotColor,
                  shape: BoxShape.circle,
                ),
              ),
            ),
          ),
        ),
      );
    }

    return Semantics(
      label: semanticsLabel,
      button: false,
      child: Tooltip(
        message: tooltip,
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

  /// Tri-state pill visuals (PRD §5 T-C8b). Colour is driven purely by the
  /// derived [connection] tri-state (GREEN / AMBER / RED); the AMBER label is
  /// refined from the underlying [server] status so a brief initial probe reads
  /// "Checking…" while a persistent online-but-server-down state reads
  /// "Server unreachable".
  (Color, String, Color) _pillVisuals(
    ConnectionStatus connection,
    ServerStatus server,
    ColorScheme scheme,
  ) {
    switch (connection) {
      case ConnectionStatus.onlineReachable:
        return (Colors.green, 'Online', scheme.onSurface);
      case ConnectionStatus.onlineUnreachable:
        // Online (or presumed online) but the server isn't confirmed up.
        final stillProbing = server == ServerStatus.probing ||
            server == ServerStatus.unknown;
        return (
          Colors.amber,
          stillProbing ? 'Checking…' : 'Server unreachable',
          scheme.onSurfaceVariant,
        );
      case ConnectionStatus.offline:
        return (scheme.error, 'Offline', scheme.error);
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

