// Settings → Global MCPs — the per-user MCP opt-in toggle screen.
// T-AP2-FL1, PRD §6.2.
//
// PRD §3.1 "Default to OFF": a brand-new user sees every catalog MCP
// toggle in the OFF position. Flipping a toggle ON triggers the
// per-user provisioning flow (PRD §6.3); flipping it OFF triggers the
// archive flow (PRD §6.5). This screen renders one row per catalog
// entry, reflects the caller's current `mcp_opt_ins`, and fires the
// Part-2 toggle routes.
//
// The catalog shown here is the fixed Part-2 set: the five Part-1
// catalog entries (sentinel, obsidian, mempalace, dbmcp, playwright)
// plus marionette — per the PRD §6.2 mockup, which spells out the
// exact rows, copy and order. Each row's description / "Stores:" /
// "Server resource:" lines come straight from that mockup.
//
// The turn-OFF path is gated by the PRD §6.5 opt-out confirmation
// dialog (T-AP2-FL4) — see [showMcpOptOutConfirmDialog] and the
// `!turnOn` branch of [_onToggle].
//
// Each row carries a per-toggle status dot (T-AP2-FL5, PRD §6.2):
// green=active, orange=provisioning, red=failed, gray=off. The dot
// updates in realtime — the controller subscribes to
// [mcpOptInStatusEventsProvider] and folds every
// `mcp.opt_in.status_change` event into [GlobalMcpsState.statuses].
//
// Deliberate scope cuts (owned by sibling tracker tasks, NOT here):
//   - The DBMCP "Connected Databases" sub-screen — T-AP2-FL2.
//   - The admin "Server resources" section — T-AP2-FL3.
//
// Per-user isolation is handled by the auth interceptor (PRD §3.6):
// every read / toggle lands against the active account's settings.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/server/server_config.dart';
import '../onboarding/first_sign_in_banner.dart';
import 'claude_workflows_creds_screen.dart';
import 'dynamic_workflow_defaults_screen.dart';
import 'global_mcps_service.dart';
import 'mcp/mcp_request_form_screen.dart';
import 'mcp_optout_confirm_dialog.dart';

// ─── Catalog metadata (PRD §6.2 mockup) ──────────────────────────────

/// One catalog row. `name` is the catalog key — it doubles as the
/// `{name}` path segment on the toggle routes and the lookup key into
/// the opted-in set.
@immutable
class GlobalMcpCatalogEntry {
  const GlobalMcpCatalogEntry({
    required this.name,
    required this.displayName,
    required this.icon,
    required this.description,
    required this.stores,
    required this.serverResource,
    this.bundledRule = false,
    this.stdioEntry,
  });

  final String name;
  final String displayName;
  final IconData icon;

  /// One-line "what it does" (mockup line 2).
  final String description;

  /// What per-user data it keeps (mockup "Stores:" line).
  final String stores;

  /// Rough server footprint (mockup "Server resource:" line).
  final String serverResource;

  /// True when this MCP ships a bundled usage rule (PRD §5.3) — a
  /// microagent attached on opt-in and detached on opt-out (§5.3.1).
  /// The five general-purpose MCPs carry one; dbmcp does not (its rule
  /// only ever exists once a user opts in per-project — §5.1.1). Drives
  /// the row's "Includes usage rules" affordance (T18 / §5.4).
  final bool bundledRule;

  /// For a transport-first **stdio** MCP (PRD §2 / T-DW1) — the npx stdio
  /// command this opt-in registers INSTEAD of provisioning a per-user
  /// docker container. `null` for the docker-image catalog MCPs. When set
  /// (shaped `{command, args}`, the [classifyMcpEntry] stdio form), the
  /// entry rides the transport-first Add-MCP lane: the opt-in writes this
  /// command into the user's `mcp_config` rather than spinning up a
  /// container, and the row shows no container footprint. Dynamic
  /// Workflows is the first such entry —
  /// `{"command":"npx","args":["-y","@bigsms/claude-workflows","mcp"]}`.
  final Map<String, Object?>? stdioEntry;

  /// True for a transport-first stdio MCP (it carries a [stdioEntry]) —
  /// i.e. a remote-bridge client like `@bigsms/claude-workflows`, not a
  /// per-user docker container. Drives the no-container copy on its row
  /// and install snackbar.
  bool get isStdio => stdioEntry != null;
}

/// The fixed Part-2 catalog — five Part-1 entries + marionette, in the
/// PRD §6.2 mockup order. The reconciler's catalog YAMLs are the
/// server-side source of truth; this list is the UI-side mirror of the
/// six rows the mockup pins down (icons + copy are presentation, so
/// they live here rather than being fetched).
const List<GlobalMcpCatalogEntry> kGlobalMcpCatalog = <GlobalMcpCatalogEntry>[
  GlobalMcpCatalogEntry(
    name: 'sentinel',
    displayName: 'Sentinel',
    icon: Icons.reviews_outlined,
    // AC-4: names the selling point (independent reviewer, second opinion),
    // echoing the "About Sentinel" dialog. A per-row info affordance is
    // [DEFERRED — no per-row info pattern] (these rows have no info dialog).
    description:
        'Independent AI code reviewer — a second opinion on every change',
    stores: 'your review history',
    serverResource: '~10 MB / project',
    bundledRule: true,
  ),
  GlobalMcpCatalogEntry(
    name: 'obsidian',
    displayName: 'Obsidian',
    icon: Icons.menu_book_outlined,
    description: 'Searchable notes vault',
    stores: 'your notes (private)',
    serverResource: '~50 MB starter',
    bundledRule: true,
  ),
  GlobalMcpCatalogEntry(
    name: 'mempalace',
    displayName: 'MemPalace',
    icon: Icons.psychology_outlined,
    description: 'Semantic memory across sessions',
    stores: 'your mined chats + code',
    serverResource: 'grows over time',
    bundledRule: true,
  ),
  GlobalMcpCatalogEntry(
    name: 'dbmcp',
    displayName: 'DBMCP',
    icon: Icons.storage_outlined,
    description: 'Connect to a SQL Server DB',
    stores: 'per-project credentials',
    serverResource: 'one container per project you connect',
  ),
  GlobalMcpCatalogEntry(
    name: 'playwright',
    displayName: 'Playwright',
    icon: Icons.theater_comedy_outlined,
    description: 'Browser automation / E2E tests',
    stores: 'nothing — a stateless browser instance',
    serverResource: '~250 MB',
    bundledRule: true,
  ),
  GlobalMcpCatalogEntry(
    name: 'marionette',
    displayName: 'Marionette',
    icon: Icons.phone_android_outlined,
    description: 'Flutter native app testing',
    stores: 'nothing — an Android emulator session',
    serverResource: '~2 GB emulator',
    bundledRule: true,
  ),
  // T-DW1 (Dynamic Workflows PRD §4). A transport-first **stdio** MCP, NOT
  // a docker catalog YAML: opting in registers the npx bridge client
  // `@bigsms/claude-workflows` in the user's mcp_config (the [stdioEntry]
  // below) so the agent gets a `run_workflow` tool that fans a hard task
  // out across many cheap workers on the user's own bridge. There is no
  // per-user container — the key stays in the user's local creds (§5).
  // T-DW3 ships the usage microagent (`mcp-catalog/rules/claude-workflows.md`,
  // the §3.2 Lane-A guidance) and flips `bundledRule` on so the row carries
  // the "Includes usage rules" affordance, exactly like the docker MCPs.
  GlobalMcpCatalogEntry(
    name: 'claude-workflows',
    displayName: 'Dynamic Workflows',
    icon: Icons.hub_outlined,
    description: 'Fan out a hard task across many cheap workers on your bridge',
    stores: 'nothing — your bridge key stays in your local creds',
    serverResource: 'none — a stdio client to your bridge',
    bundledRule: true,
    stdioEntry: <String, Object?>{
      'command': 'npx',
      'args': <String>['-y', '@bigsms/claude-workflows', 'mcp'],
    },
  ),
];

// ─── Screen state controller ─────────────────────────────────────────

@immutable
class GlobalMcpsState {
  const GlobalMcpsState({
    this.isLoading = false,
    this.optedIn = const <String>{},
    this.statuses = const <String, McpOptInStatus>{},
    this.toggling = const <String>{},
    this.unauthorized = false,
    this.loadError,
  });

  /// True while the initial `GET /api/v1/settings` is in flight.
  final bool isLoading;

  /// Catalog names the caller is currently opted into.
  final Set<String> optedIn;

  /// Per-MCP lifecycle status keyed by catalog name (T-AP2-FL5).
  /// Seeded by the initial load and kept current by the
  /// [mcpOptInStatusEventsProvider] realtime feed. A name absent here
  /// resolves to [McpOptInStatus.off] (or [McpOptInStatus.active] if
  /// it is opted in but the server sent no status) — see [statusFor].
  final Map<String, McpOptInStatus> statuses;

  /// Catalog names whose toggle request is in flight (drives the
  /// per-row spinner + disables that one switch).
  final Set<String> toggling;

  /// 401/403 observed on the last call.
  final bool unauthorized;

  /// Error from the initial opt-ins load (null on success). Toggle
  /// errors are NOT stored here — they surface as a snackbar instead.
  final String? loadError;

  /// The status dot colour-state for catalog entry [name] (T-AP2-FL5).
  /// Falls back to [McpOptInStatus.active] for an opted-in MCP with no
  /// explicit status, and [McpOptInStatus.off] otherwise.
  McpOptInStatus statusFor(String name) {
    final s = statuses[name];
    if (s != null) return s;
    return optedIn.contains(name) ? McpOptInStatus.active : McpOptInStatus.off;
  }

  GlobalMcpsState copyWith({
    bool? isLoading,
    Set<String>? optedIn,
    Map<String, McpOptInStatus>? statuses,
    Set<String>? toggling,
    bool? unauthorized,
    String? loadError,
    bool clearLoadError = false,
  }) {
    return GlobalMcpsState(
      isLoading: isLoading ?? this.isLoading,
      optedIn: optedIn ?? this.optedIn,
      statuses: statuses ?? this.statuses,
      toggling: toggling ?? this.toggling,
      unauthorized: unauthorized ?? this.unauthorized,
      loadError: clearLoadError ? null : (loadError ?? this.loadError),
    );
  }
}

class GlobalMcpsController extends StateNotifier<GlobalMcpsState> {
  GlobalMcpsController({required Ref ref})
    : _ref = ref,
      super(const GlobalMcpsState());

  final Ref _ref;

  Future<void> refresh() async {
    state = state.copyWith(
      isLoading: true,
      unauthorized: false,
      clearLoadError: true,
    );
    final service = _ref.read(globalMcpsServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final r = await service.getOptIns(baseUrl: baseUrl);
    if (!mounted) return;
    switch (r) {
      case GetMcpOptInsOk(:final optedIn, :final statuses):
        state = state.copyWith(
          isLoading: false,
          unauthorized: false,
          optedIn: optedIn,
          statuses: statuses,
        );
      case GetMcpOptInsUnauthorized():
        state = state.copyWith(isLoading: false, unauthorized: true);
      case GetMcpOptInsError(:final message):
        state = state.copyWith(isLoading: false, loadError: message);
    }
  }

  /// Folds one realtime `mcp.opt_in.status_change` event (T-AP2-FL5)
  /// into the state. An [McpOptInStatus.off] event drops the MCP from
  /// both the opt-in set and the status map (gray dot, switch OFF);
  /// any other status keeps it opted in (switch ON) with the new dot
  /// colour. The screen wires this to [mcpOptInStatusEventsProvider]
  /// via `ref.listen` in its build.
  void applyStatusEvent(McpOptInStatusEvent event) {
    if (!mounted) return;
    final nextStatuses = <String, McpOptInStatus>{...state.statuses};
    final nextOptedIn = <String>{...state.optedIn};
    if (event.status == McpOptInStatus.off) {
      nextStatuses.remove(event.name);
      nextOptedIn.remove(event.name);
    } else {
      nextStatuses[event.name] = event.status;
      nextOptedIn.add(event.name);
    }
    state = state.copyWith(optedIn: nextOptedIn, statuses: nextStatuses);
  }

  /// Toggle [name] ON ([turnOn] true) or OFF.
  ///
  /// Installs are confirm-then-show: after the POST returns, the controller
  /// re-fetches `GET /api/v1/settings` and only renders Uninstall once the
  /// refreshed opt-in set contains [name]. This keeps the UI honest when the
  /// server accepts the POST but persistence/reconciliation later fails.
  Future<ToggleMcpOptInResult> toggle(String name, bool turnOn) async {
    if (state.toggling.contains(name)) {
      return const ToggleMcpOptInError('A change is already in progress.');
    }
    state = state.copyWith(toggling: <String>{...state.toggling, name});
    final service = _ref.read(globalMcpsServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final r = turnOn
        ? await service.optIn(baseUrl: baseUrl, name: name)
        : await service.optOut(baseUrl: baseUrl, name: name);
    if (!mounted) return r;
    final nextToggling = <String>{...state.toggling}..remove(name);
    switch (r) {
      case ToggleMcpOptInOk():
        final confirmed = await service.getOptIns(baseUrl: baseUrl);
        if (!mounted) return r;
        switch (confirmed) {
          case GetMcpOptInsOk(:final optedIn, :final statuses):
            state = state.copyWith(
              toggling: nextToggling,
              optedIn: optedIn,
              statuses: statuses,
              unauthorized: false,
            );
            if (turnOn && !optedIn.contains(name)) {
              return const ToggleMcpOptInError(
                'Install failed — Retry. The server accepted the request but '
                'did not confirm the opt-in on refresh.',
              );
            }
          case GetMcpOptInsUnauthorized():
            state = state.copyWith(toggling: nextToggling, unauthorized: true);
            return const ToggleMcpOptInUnauthorized();
          case GetMcpOptInsError(:final message):
            state = state.copyWith(toggling: nextToggling);
            return ToggleMcpOptInError(message);
        }
      case ToggleMcpOptInUnauthorized():
        state = state.copyWith(toggling: nextToggling, unauthorized: true);
      case ToggleMcpOptInError():
        // Leave [optedIn] untouched — the switch springs back to its
        // pre-tap position on the next build.
        state = state.copyWith(toggling: nextToggling);
    }
    return r;
  }
}

final globalMcpsControllerProvider =
    StateNotifierProvider.autoDispose<GlobalMcpsController, GlobalMcpsState>((
      ref,
    ) {
      final c = GlobalMcpsController(ref: ref);
      // ignore: discarded_futures
      c.refresh();
      return c;
    });

// ─── Screen ──────────────────────────────────────────────────────────

class GlobalMcpsScreen extends ConsumerWidget {
  const GlobalMcpsScreen({super.key});

  /// Route path — the "Recommended MCPs" surface, reached from the
  /// "Browse recommended" AppBar action on `My MCP servers`
  /// (`McpGlobalScreen`) when `kRecommendedMcpsEnabled` is on, or by
  /// admin deep-link otherwise. Renamed from `'/settings/global-mcps'`
  /// in T-RC-8 (PRD §134 "Wire the Recommended screen").
  static const String routePath = '/settings/mcp/recommended';
  static const String routeName = 'global-mcps';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(globalMcpsControllerProvider);
    final ctrl = ref.read(globalMcpsControllerProvider.notifier);

    // T-AP2-FL5: fold realtime `mcp.opt_in.status_change` events into
    // the controller so each toggle's status dot tracks the server.
    ref.listen<AsyncValue<McpOptInStatusEvent>>(mcpOptInStatusEventsProvider, (
      previous,
      next,
    ) {
      next.whenData(ctrl.applyStatusEvent);
    });

    Widget body;
    if (state.isLoading) {
      body = ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [
          SizedBox(height: 120),
          Center(child: CircularProgressIndicator()),
          SizedBox(height: 16),
          Center(child: Text('Loading your MCPs…')),
        ],
      );
    } else if (state.unauthorized) {
      body = ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [SizedBox(height: 96), _Unauthorized()],
      );
    } else if (state.loadError != null) {
      body = ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          const SizedBox(height: 96),
          _LoadFailed(message: state.loadError!),
        ],
      );
    } else {
      body = ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.symmetric(vertical: 8),
        children: [
          const _Intro(),
          for (final entry in kGlobalMcpCatalog)
            _McpToggleTile(
              entry: entry,
              isOptedIn: state.optedIn.contains(entry.name),
              isBusy: state.toggling.contains(entry.name),
              status: state.statusFor(entry.name),
              // DBMCP is per-user-per-project (PRD §3.4): Install routes
              // to the per-project setup screen instead of firing the
              // opt-in toggle directly.
              onInstall: () => entry.name == 'dbmcp'
                  ? context.push('/settings/dbmcp-projects')
                  : _onToggle(context, ref, entry, true),
              onUninstall: () => _onToggle(context, ref, entry, false),
              // T-DW2: the Dynamic Workflows stdio MCP needs the user's
              // own bridge endpoint + key to do anything. Surface a
              // "Set bridge credentials" action that routes to the
              // per-user creds screen — separate from the opt-in toggle
              // (which just registers the stdio entry in T-DW1).
              onConfigure: entry.name == 'claude-workflows'
                  ? () => context.push(ClaudeWorkflowsCredsScreen.routePath)
                  : null,
              // T-DW6: the Dynamic Workflows row also carries a "Dynamic
              // Workflow defaults" action — per-user model overrides +
              // concurrency + the maxAgents cost-guardrail ceiling.
              onConfigureDefaults: entry.name == 'claude-workflows'
                  ? () => context.push(DynamicWorkflowDefaultsScreen.routePath)
                  : null,
            ),
          // PRD §6.1 (T14): a "Request an MCP" entry point for tools that
          // aren't in the catalog. Opens the request form cold (no prefill).
          const _RequestMcpButton(),
          const SizedBox(height: 24),
        ],
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Recommended MCPs'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: state.isLoading ? null : ctrl.refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: RefreshIndicator(onRefresh: ctrl.refresh, child: body),
    );
  }

  Future<void> _onToggle(
    BuildContext context,
    WidgetRef ref,
    GlobalMcpCatalogEntry entry,
    bool turnOn,
  ) async {
    // PRD §6.5 (T-AP2-FL4): an opt-out (ON → OFF) must be confirmed via
    // the per-MCP wording dialog before the `DELETE` toggle fires. A
    // cancel / barrier-dismiss leaves [optedIn] untouched, so the switch
    // springs back to ON on the next build. Turn-ON is never gated.
    if (!turnOn) {
      final confirmed = await showMcpOptOutConfirmDialog(context, entry: entry);
      if (!context.mounted || !confirmed) return;
    }
    final messenger = ScaffoldMessenger.maybeOf(context);
    final r = await ref
        .read(globalMcpsControllerProvider.notifier)
        .toggle(entry.name, turnOn);
    if (!context.mounted) return;
    switch (r) {
      case ToggleMcpOptInOk():
        if (turnOn) {
          // PRD §6.1 (T-AP2-FL6): a first MCP opt-in retires the
          // first-sign-in banner. Fire-and-forget — the banner
          // controller persists the flag best-effort.
          unawaited(
            ref
                .read(firstSignInBannerControllerProvider.notifier)
                .markMcpOptedIn(),
          );
        }
        messenger?.showSnackBar(
          SnackBar(
            content: Text(
              turnOn
                  // A transport-first stdio MCP (T-DW1) has no per-user
                  // container to spin up — it just registers the bridge
                  // client — so it gets its own no-container copy.
                  ? (entry.isStdio
                        ? 'Enabling ${entry.displayName} — connecting to '
                              'your bridge'
                        : 'Installing ${entry.displayName} — your isolated '
                              'container will be ready in ~30s')
                  : '${entry.displayName} uninstalled',
            ),
          ),
        );
      case ToggleMcpOptInUnauthorized():
        messenger?.showSnackBar(
          const SnackBar(
            content: Text('Your session expired. Please sign in again.'),
          ),
        );
      case ToggleMcpOptInError(:final message):
        messenger?.showSnackBar(SnackBar(content: Text(message)));
    }
  }
}

// ─── Intro blurb ─────────────────────────────────────────────────────

class _Intro extends StatelessWidget {
  const _Intro();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Text(
        // PRD §5.4 (T18): the framing flips from "Default to OFF" to
        // "on by default — turn off any you don't need", reflecting the
        // §5.2 seeded opt-ins. Each runs in your isolated container, and
        // the ones marked "Includes usage rules" attach a how-to-use
        // microagent that comes and goes with the toggle (§5.3.1).
        'These are on by default — turn off any you don\'t need. Each runs '
        'in your isolated container, and the ones marked "Includes usage '
        'rules" attach a how-to-use rule that turns on and off with them.',
        style: theme.textTheme.bodyMedium?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}

// ─── Request-an-MCP entry point (PRD §6.1 / T14) ─────────────────────

class _RequestMcpButton extends StatelessWidget {
  const _RequestMcpButton();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            "Don't see what you need?",
            style: theme.textTheme.bodyMedium?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            key: const ValueKey('global-mcp-request-cta'),
            onPressed: () => context.push(McpRequestFormScreen.routePath),
            icon: const Icon(Icons.add_circle_outline),
            label: const Text('Request an MCP'),
          ),
        ],
      ),
    );
  }
}

// ─── Row tile ────────────────────────────────────────────────────────

class _McpToggleTile extends StatelessWidget {
  const _McpToggleTile({
    required this.entry,
    required this.isOptedIn,
    required this.isBusy,
    required this.status,
    required this.onInstall,
    required this.onUninstall,
    this.onConfigure,
    this.onConfigureDefaults,
  });

  final GlobalMcpCatalogEntry entry;
  final bool isOptedIn;
  final bool isBusy;

  /// Per-MCP lifecycle status, painted as the row's status dot
  /// (T-AP2-FL5).
  final McpOptInStatus status;

  /// Fired by the "Install" CTA (shown when [isOptedIn] is false).
  final VoidCallback onInstall;

  /// Fired by the "Uninstall" CTA (shown when [isOptedIn] is true).
  final VoidCallback onUninstall;

  /// Optional secondary action — for the Dynamic Workflows stdio MCP
  /// (T-DW2) this routes to the per-user "bridge credentials" screen.
  /// Rendered as a small inline "Set bridge credentials" button under
  /// the description when non-null. Null for every docker-image MCP.
  final VoidCallback? onConfigure;

  /// Optional tertiary action — for the Dynamic Workflows stdio MCP
  /// (T-DW6) this routes to the per-user "Dynamic Workflow defaults"
  /// screen (model overrides + concurrency + the maxAgents ceiling).
  /// Rendered as a small inline "Dynamic Workflow defaults" button under
  /// the description when non-null. Null for every other MCP.
  final VoidCallback? onConfigureDefaults;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    // PRD T-RC-8 per-row CTA: a primary "Install" when the preset is not
    // in the caller's opt-in set, an "Uninstall" outlined button once it
    // is. The opt-out confirmation dialog (PRD §6.5) is fired by the
    // parent's [onUninstall] callback before the DELETE lands.
    final Widget control = isBusy
        ? const SizedBox(
            width: 88,
            height: 24,
            child: Center(
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          )
        : isOptedIn
        ? OutlinedButton(
            key: ValueKey('global-mcp-uninstall-${entry.name}'),
            onPressed: onUninstall,
            child: const Text('Uninstall'),
          )
        : FilledButton(
            key: ValueKey('global-mcp-install-${entry.name}'),
            onPressed: onInstall,
            child: const Text('Install'),
          );

    return Card(
      key: ValueKey('global-mcp-tile-${entry.name}'),
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Icon(entry.icon, color: scheme.primary),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      _StatusDot(name: entry.name, status: status),
                      const SizedBox(width: 8),
                      Flexible(
                        child: Text(
                          entry.displayName,
                          style: theme.textTheme.titleMedium,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(entry.description, style: theme.textTheme.bodyMedium),
                  // PRD §3.4: DBMCP is per-user-per-project, so its
                  // Install routes to the per-project setup screen.
                  if (entry.name == 'dbmcp')
                    Text(
                      'Requires per-project setup',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: scheme.primary,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  // PRD §5.4 (T18): a small affordance telling the user
                  // that enabling/disabling also attaches/detaches the
                  // bundled usage rule (§5.3.1). Shown only on MCPs that
                  // ship a rule (the five general-purpose ones) — dbmcp
                  // has no bundled rule, so this never renders for it.
                  if (entry.bundledRule)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Row(
                        key: ValueKey('global-mcp-rules-${entry.name}'),
                        children: [
                          Icon(
                            Icons.auto_stories_outlined,
                            size: 14,
                            color: scheme.onSurfaceVariant,
                          ),
                          const SizedBox(width: 4),
                          Flexible(
                            child: Text(
                              'Includes usage rules',
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: scheme.onSurfaceVariant,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  // T-DW2: the Dynamic Workflows row carries a
                  // "Set bridge credentials" action so the opted-in user
                  // can provision their per-user bridge endpoint + key.
                  if (onConfigure != null)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        key: ValueKey('global-mcp-configure-${entry.name}'),
                        onPressed: onConfigure,
                        icon: const Icon(Icons.key_outlined, size: 18),
                        label: const Text('Set bridge credentials'),
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          visualDensity: VisualDensity.compact,
                        ),
                      ),
                    ),
                  // T-DW6: the Dynamic Workflows row also exposes a
                  // "Dynamic Workflow defaults" action (model overrides +
                  // concurrency + the maxAgents cost-guardrail ceiling).
                  if (onConfigureDefaults != null)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        key: ValueKey(
                          'global-mcp-configure-defaults-${entry.name}',
                        ),
                        onPressed: onConfigureDefaults,
                        icon: const Icon(Icons.tune, size: 18),
                        label: const Text('Dynamic Workflow defaults'),
                        style: TextButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 4),
                          visualDensity: VisualDensity.compact,
                        ),
                      ),
                    ),
                  const SizedBox(height: 4),
                  Text(
                    'Stores: ${entry.stores}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                  Text(
                    'Server resource: ${entry.serverResource}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            control,
          ],
        ),
      ),
    );
  }
}

// ─── Status dot (T-AP2-FL5) ──────────────────────────────────────────

/// PRD §6.2 / T-AP2-FL5 status → colour mapping. Fixed Material
/// swatches — deliberately NOT theme-derived — so the mapping is the
/// PRD's literal "green=active, orange=provisioning, red=failed,
/// gray=off".
Color mcpOptInStatusColor(McpOptInStatus status) {
  switch (status) {
    case McpOptInStatus.active:
      return Colors.green;
    case McpOptInStatus.provisioning:
      return Colors.orange;
    case McpOptInStatus.failed:
      return Colors.red;
    case McpOptInStatus.off:
      return Colors.grey;
  }
}

/// Human-readable label for a status, used as the dot's tooltip /
/// accessibility text.
String _mcpOptInStatusLabel(McpOptInStatus status) {
  switch (status) {
    case McpOptInStatus.active:
      return 'Active';
    case McpOptInStatus.provisioning:
      return 'Setting up…';
    case McpOptInStatus.failed:
      return 'Setup failed';
    case McpOptInStatus.off:
      return 'Off';
  }
}

/// The small coloured circle painted on each MCP row (T-AP2-FL5). The
/// keyed [Container] lets widget tests read the dot's colour back, and
/// the [Tooltip] doubles as the accessibility label.
class _StatusDot extends StatelessWidget {
  const _StatusDot({required this.name, required this.status});

  final String name;
  final McpOptInStatus status;

  @override
  Widget build(BuildContext context) {
    final label = _mcpOptInStatusLabel(status);
    return Tooltip(
      message: label,
      child: Semantics(
        label: 'Status: $label',
        child: Container(
          key: ValueKey('global-mcp-status-$name'),
          width: 10,
          height: 10,
          decoration: BoxDecoration(
            color: mcpOptInStatusColor(status),
            shape: BoxShape.circle,
          ),
        ),
      ),
    );
  }
}

// ─── Unauthorized / load-failed states ───────────────────────────────

class _Unauthorized extends StatelessWidget {
  const _Unauthorized();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.lock_person_outlined,
              size: 64,
              color: scheme.onSurfaceVariant,
            ),
            const SizedBox(height: 12),
            Text('Sign-in required', style: text.titleMedium),
            const SizedBox(height: 4),
            Text(
              "Your session expired. We'll send you back to sign in.",
              style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}

class _LoadFailed extends StatelessWidget {
  const _LoadFailed({required this.message});
  final String message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.error_outline, size: 64, color: scheme.error),
            const SizedBox(height: 12),
            Text("Couldn't load your MCPs", style: text.titleMedium),
            const SizedBox(height: 4),
            Text(
              message,
              style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}
