// Root app widget — sets up theming and routing.
//
// Routing rules (PRD §7.1, §7.8 + §9 "JWT expires after 30 days"):
//   - When no active account is present, every route except
//     `/onboarding` redirects to `/onboarding` so the user lands in the
//     wizard's "Sign in with GitHub" step.
//   - Once an active account is present AND the wizard's persisted
//     completion flag is set, `/onboarding` redirects to `/` (the
//     HomeScreen). This is what carries the user out of the wizard
//     after step 4 (the default-model confirmation) finishes.
//   - If the completion flag is NOT set yet (the user has signed in
//     mid-wizard — this is the cold-start first-run path), the redirect
//     LEAVES the user on `/onboarding` so step 4 can render — see
//     `features/onboarding/onboarding_completion_store.dart`.
//   - The AuthInterceptor (see `core/api/auth_interceptor.dart`) flips
//     the active-account pointer to "signed out" on any 401, then the
//     `authControllerProvider` change triggers a re-evaluation of this
//     redirect and the user is sent back to sign-in automatically —
//     no widget needs to know about it.

import 'dart:async';
import 'dart:io' show Platform;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'core/auth/account.dart';
import 'core/auth/auth_controller.dart';
import 'core/auth/refresh_service.dart';
import 'features/active_runs/active_runs_screen.dart';
import 'features/conversations/chat_screen.dart';
import 'features/conversations/new_chat/new_chat_screen.dart';
import 'features/conversations/new_chat/new_chat_picker_screen.dart';
import 'core/cache/cache_maintenance.dart';
import 'core/cache/cache_warmer.dart';
import 'features/conversations/outbox_flusher.dart';
import 'features/home/home_screen.dart';
import 'features/onboarding/onboarding_completion_store.dart';
import 'features/onboarding/onboarding_screen.dart';
import 'features/projects/project_detail_screen.dart';
import 'features/projects/project_list_screen.dart';
import 'features/settings/agent_config_sync/agent_config_sync_screen.dart';
import 'features/settings/agent_config_sync/project_configs_screen.dart';
import 'features/ide_chats/external_ide_chat_screen.dart';
import 'features/ide_chats/ide_chats_list_screen.dart';
import 'features/local_models/model_manager_screen.dart';
import 'features/settings/connect_agent/connect_agent_screen.dart';
import 'features/settings/connect_agent/connected_agents_screen.dart';
import 'features/settings/claude_workflows_creds_screen.dart';
import 'features/settings/dynamic_workflow_defaults_screen.dart';
import 'features/settings/dbmcp_projects_screen.dart';
import 'features/settings/global_mcps_screen.dart';
import 'features/settings/import/repo_sync_import_screen.dart';
import 'features/settings/knowledge_health/knowledge_health_screen.dart';
import 'features/settings/linked_providers/linked_providers_screen.dart';
import 'features/settings/llm_profiles/autopilot_models_screen.dart';
import 'features/settings/llm_profiles/llm_profiles_screen.dart';
import 'features/settings/llm_profiles/llm_provider.dart';
import 'features/settings/llm_profiles/model_discovery_service.dart';
import 'features/settings/llm_profiles/provider_credentials_screen.dart';
import 'features/settings/llm_profiles/provider_picker_screen.dart';
import 'features/settings/llm_profiles/provider_select_models_screen.dart';
import 'features/settings/llm_profiles/role_cascade_screen.dart';
import 'features/settings/mcp/mcp_block_dialog.dart';
import 'features/settings/mcp/mcp_global_screen.dart';
import 'features/settings/mcp/mcp_paste_import_screen.dart';
import 'features/settings/mcp/mcp_request_form_screen.dart';
import 'features/settings/mcp_catalog/mcp_catalog_screen.dart';
import 'features/settings/memory/memory_screen.dart';
import 'features/settings/notify/notify_project_overrides_screen.dart';
import 'features/settings/notify/notify_settings_screen.dart';
import 'features/install_hub/install_hub_screen.dart';
import 'features/settings/project_settings/project_settings_screen.dart';
import 'features/settings/rules/rules_global_screen.dart';
import 'features/settings/rules/rules_paste_import_screen.dart';
import 'features/settings/rules/rules_project_screen.dart';
import 'features/settings/server/server_settings_screen.dart';
import 'features/settings/settings_hub/settings_hub_screen.dart';
import 'features/settings/system_prompt/system_prompt_screen.dart';
import 'features/settings/theme/theme_controller.dart';
import 'features/share_intake/share_intake_screen.dart';
import 'screens/ralph_archives_screen.dart';
import 'screens/ralph_dashboard_screen.dart';
import 'screens/ralph_progress_screen.dart';
import 'screens/ralph_queue_screen.dart';
import 'screens/ralph_stream_screen.dart';
import 'services/background_polling.dart';
import 'services/fcm_lifecycle_coordinator.dart';
import 'services/image_attachment_service.dart';
import 'services/push_notification_service.dart';
import 'services/share_intake_service.dart';

/// Path the auth redirect sends signed-out users to.
const String kSignInRoute = '/onboarding';

/// Path the auth redirect sends signed-in users to once onboarding is
/// complete (PRD §7.1).
const String kHomeRoute = '/';

/// Top-level go_router instance. Provider-scoped so future iterations
/// can override it in tests or swap initial routes based on auth state.
final goRouterProvider = Provider<GoRouter>((ref) {
  // `refreshListenable` wakes the router up when `authControllerProvider`
  // emits a new value (sign-in succeeded, or 401 cleared the active
  // pointer). Without it `redirect` would only fire on route changes,
  // and a background 401 would leave the user stranded on the home
  // screen with an empty header. See go_router's `refreshListenable` doc.
  final notifier = _AuthRouterListenable(ref);
  ref.onDispose(notifier.dispose);

  return GoRouter(
    initialLocation: kHomeRoute,
    refreshListenable: notifier,
    redirect: (context, state) {
      final auth = ref.read(authControllerProvider);
      // While we're loading from secure storage at startup, stay put —
      // we'll re-evaluate the redirect on the next tick.
      if (auth.isLoading) return null;
      final account = auth.valueOrNull;
      final goingToSignIn = state.matchedLocation == kSignInRoute;
      if (account == null) {
        // Signed out: every route except `/onboarding` funnels through
        // the wizard's "Sign in with GitHub" step.
        return goingToSignIn ? null : kSignInRoute;
      }
      // Signed in. Two sub-cases:
      //   1) Onboarding wizard has previously been completed → keep
      //      them off `/onboarding` so a finished sign-in immediately
      //      lands on the HomeScreen and a returning user never
      //      re-sees the welcome page on cold start.
      //   2) Wizard has not been completed yet → allow `/onboarding`
      //      so step 4 (the default-model confirmation) can render
      //      after the OAuth flow lands them with an active account
      //      (PRD §7.8 4-step wizard).
      final completed = ref.read(onboardingCompletedProvider);
      if (goingToSignIn) {
        return completed ? kHomeRoute : null;
      }
      return null;
    },
    routes: <RouteBase>[
      GoRoute(
        // The `/` route hosts the persistent tabbed shell (Home / Projects /
        // Autopilot / Settings) behind one bottom NavigationBar. Tapping a tab
        // swaps the body in place (IndexedStack, state preserved) — it does NOT
        // push a page. ChatScreen + every detail route below remain SEPARATE
        // top-level routes pushed ON TOP of this shell, so the bottom nav bar
        // is hidden on the chat page (full screen for the conversation).
        path: kHomeRoute,
        name: 'home',
        builder: (context, state) => const HomeShell(),
      ),
      GoRoute(
        path: kSignInRoute,
        name: 'onboarding',
        builder: (context, state) => const OnboardingScreen(),
      ),
      GoRoute(
        path: ProjectListScreen.routePath,
        name: ProjectListScreen.routeName,
        builder: (context, state) => const ProjectListScreen(),
      ),
      GoRoute(
        // `owner/repo` is passed as a query parameter rather than a
        // path segment because GitHub repo names contain a `/` that
        // go_router would otherwise interpret as a path separator.
        // The screen reads `state.uri.queryParameters['repo']`.
        path: ProjectDetailScreen.routePath,
        name: ProjectDetailScreen.routeName,
        builder: (context, state) {
          final repo = state.uri.queryParameters['repo'] ?? '';
          final provider =
              state.uri.queryParameters['gitProvider'] ?? 'github';
          return ProjectDetailScreen(fullName: repo, gitProvider: provider);
        },
      ),
      GoRoute(
        // Conversation UUIDs are opaque strings; safe as a path
        // segment (no embedded `/`).
        path: ChatScreen.routePath,
        name: ChatScreen.routeName,
        builder: (context, state) {
          final id = state.pathParameters['id'] ?? '';
          // Optimistic new-chat hand-off (Issues 7+8): the launcher opens the
          // real ChatScreen for a pre-minted id with warmup running in the
          // background, passing a NewChatHandoff so the chat can read the
          // matching warmup state + flush the first message on READY.
          final handoff =
              state.extra is NewChatHandoff ? state.extra as NewChatHandoff : null;
          return ChatScreen(conversationId: id, newChatHandoff: handoff);
        },
      ),
      GoRoute(
        // Same query-param trick as ProjectDetailScreen — the repo
        // is `owner/repo` and contains a `/` which go_router would
        // otherwise treat as a path separator.
        path: NewChatScreen.routePath,
        name: NewChatScreen.routeName,
        builder: (context, state) {
          final repo = state.uri.queryParameters['repo'] ?? '';
          final provider =
              state.uri.queryParameters['gitProvider'] ?? 'github';
          return NewChatScreen(fullName: repo, gitProvider: provider);
        },
      ),
      GoRoute(
        // GOCODE_CHAT_HOME_UX §2.5: the new-chat picker page opened by the
        // Home "New chat" button. A pushed route so the back button returns
        // to Home. Its body (search + "New Project" row + recency-sorted
        // projects) is filled in by the deliverable-5 tasks.
        path: NewChatPickerScreen.routePath,
        name: NewChatPickerScreen.routeName,
        builder: (context, state) => const NewChatPickerScreen(),
      ),
      GoRoute(
        path: ActiveRunsScreen.routePath,
        name: ActiveRunsScreen.routeName,
        builder: (context, state) => const ActiveRunsScreen(),
      ),
      GoRoute(
        // M6 tracker line: "LLM Profiles tab" — see PRD §7.7.
        // Mounted under `/settings/profiles` rather than as a tab of
        // a full SettingsScreen because the sibling tabs (System
        // prompt, Rules, MCP, Server, About) are still future
        // tracker items. The route name is stable so a later
        // SettingsScreen with a TabBar can include this route as
        // its first tab without breaking deep links.
        path: LlmProfilesScreen.routePath,
        name: LlmProfilesScreen.routeName,
        builder: (context, state) => const LlmProfilesScreen(),
      ),
      GoRoute(
        // Five-Bug Fix PRD §2.3 T1.4 — Autopilot models sub-screen
        // (Worker, Oracle, Oracle Prime model setup). Pushed from the
        // "Autopilot models" menu item on the LLM Profiles screen.
        path: AutopilotModelsScreen.routePath,
        name: AutopilotModelsScreen.routeName,
        builder: (context, state) => const AutopilotModelsScreen(),
      ),
      GoRoute(
        // PER_ROLE_CASCADE — dedicated per-role model-cascade page. The three
        // Autopilot role tiles on the LLM Profiles screen push here by name
        // with a `:role` slug (worker / oracle / oracle-prime). An unknown
        // slug falls back to the Worker page rather than 404-ing a deep link.
        path: RoleCascadeScreen.routePath,
        name: RoleCascadeScreen.routeName,
        builder: (context, state) {
          final role =
              CascadeRole.fromSlug(state.pathParameters['role']) ??
                  CascadeRole.worker;
          return RoleCascadeScreen(role: role);
        },
      ),
      GoRoute(
        // Offline-Ask PRD §5 T-L2 — the in-app Model Manager
        // (Settings → "On-device models"). Pushed by name so it lands on top
        // of the settings hub with a working back arrow.
        path: ModelManagerScreen.routePath,
        name: ModelManagerScreen.routeName,
        builder: (context, state) => const ModelManagerScreen(),
      ),
      GoRoute(
        // T-LP-6 (POCKETHANDS LLM Profiles overhaul §2) — the new
        // "Add LLM provider" entry point. The LLM Profiles list FAB
        // (and the empty-state CTA) push here instead of opening the
        // old create-form dialog directly. Each provider tile pushes
        // the per-provider BYOK credentials route registered by
        // T-LP-7 under [ProviderPickerScreen.credentialsRouteName].
        path: ProviderPickerScreen.routePath,
        name: ProviderPickerScreen.routeName,
        builder: (context, state) => ProviderPickerScreen(
          // T-F4: the onboarding "Quick free setup" choice deep-links here
          // with `?group=byoKeyFree` to land the user straight on the free
          // BYO-key options. An unknown/absent value shows all groups.
          restrictToGroup: _providerGroupFromId(
            state.uri.queryParameters[ProviderPickerScreen.groupQueryParam],
          ),
        ),
      ),
      GoRoute(
        // T-LP-7 (POCKETHANDS LLM Profiles overhaul §2) — per-provider
        // BYOK credentials form. The picker pushes here by name with the
        // chosen provider's `routeId` as `:providerId`. On a successful
        // discovery this pushes the T-LP-8 multi-select route; otherwise
        // it falls back to manual model entry (AC-5).
        path: ProviderCredentialsScreen.routePath,
        name: ProviderPickerScreen.credentialsRouteName,
        builder: (context, state) => ProviderCredentialsScreen(
          provider:
              LlmProvider.fromRouteId(state.pathParameters['providerId']!),
        ),
      ),
      GoRoute(
        // T-LP-8 (POCKETHANDS LLM Profiles overhaul §2) — multi-select
        // model list. The credentials screen pushes here by name on a
        // successful discovery, passing the chosen provider + credentials +
        // discovered models as a typed record in `extra`. "Create profiles"
        // creates one profile per selected model (AC-4 / AC-6 / §4.1).
        path: ProviderSelectModelsScreen.routePath,
        name: ProviderCredentialsScreen.selectModelsRouteName,
        builder: (context, state) {
          final args = state.extra
              as (LlmProvider, String, String, List<DiscoveredModel>);
          return ProviderSelectModelsScreen(
            provider: args.$1,
            baseUrl: args.$2,
            apiKey: args.$3,
            models: args.$4,
          );
        },
      ),
      GoRoute(
        // M6 tracker line: "System prompt tab (after applying server
        // patch §5.1)" — see PRD §7.7. Mounted under
        // `/settings/system-prompt` rather than as a tab of a full
        // SettingsScreen because the sibling tabs (Rules, MCP,
        // Server, About) are still future tracker items. The route
        // name is stable so a later SettingsScreen with a TabBar
        // can include this route without breaking deep links.
        path: SystemPromptScreen.routePath,
        name: SystemPromptScreen.routeName,
        builder: (context, state) => const SystemPromptScreen(),
      ),
      GoRoute(
        // M6 tracker line: "Rules tab — Global side (after applying
        // server patch §5.2)" — see PRD §7.7. Mounted standalone at
        // `/settings/rules` for this iter; the project-side
        // tracker item will turn this path into a parent with a
        // TabBar (Global | Project) without breaking deep links.
        path: RulesGlobalScreen.routePath,
        name: RulesGlobalScreen.routeName,
        builder: (context, state) => const RulesGlobalScreen(),
      ),
      GoRoute(
        // M6 tracker line: "Rules tab — Project side (read-only via
        // `/app-conversations/{id}/skills`)" — see PRD §7.7. Mounted
        // at `/conversations/:id/rules` so the screen has an
        // unambiguous "currently selected project" via the
        // conversation it's tied to. Reached from the ChatScreen
        // overflow menu ("View rules").
        path: RulesProjectScreen.routePath,
        name: RulesProjectScreen.routeName,
        builder: (context, state) {
          final id = state.pathParameters['id'] ?? '';
          return RulesProjectScreen(conversationId: id);
        },
      ),
      GoRoute(
        // T8 (PRD §7.2) — phone-side "Paste a rule" import flow (the rules half
        // of §7.2; the MCP half is `McpPasteImportScreen`). Mounted standalone
        // at `/settings/rules/import` for deep links; a Settings entry-point
        // tile is a separate follow-up (same precedent as the sibling import
        // screens).
        path: RulesPasteImportScreen.routePath,
        name: RulesPasteImportScreen.routeName,
        builder: (context, state) => const RulesPasteImportScreen(),
      ),
      GoRoute(
        // M6 tracker line: "MCP tab — Global side" — see PRD §7.7.
        // Mounted standalone at `/settings/mcp` for this iter; the
        // project-side tracker item is a future task that will turn
        // this path into a parent with a TabBar (Global | Project)
        // without breaking deep links.
        path: McpGlobalScreen.routePath,
        name: McpGlobalScreen.routeName,
        builder: (context, state) => const McpGlobalScreen(),
      ),
      GoRoute(
        // T7 (PRD §7.2) — phone-side "Paste MCP JSON" import flow. Mounted
        // standalone at `/settings/mcp/import` for deep links; a Settings
        // entry-point tile is a separate follow-up (matching how the sibling
        // `agent_config_sync` import screen was mounted standalone).
        path: McpPasteImportScreen.routePath,
        name: McpPasteImportScreen.routeName,
        builder: (context, state) => const McpPasteImportScreen(),
      ),
      GoRoute(
        // T14 (PRD §6.1) — "Request a global MCP" form. Reached from the
        // §4.2 non-portable block dialog's "Request this MCP" CTA (which
        // passes a `McpRequestPrefill` via `state.extra` so the form opens
        // pre-filled) and from the "Request an MCP" button on the Recommended
        // MCPs screen (no extra → an empty form).
        path: McpRequestFormScreen.routePath,
        name: McpRequestFormScreen.routeName,
        builder: (context, state) => McpRequestFormScreen(
          prefill: state.extra is McpRequestPrefill
              ? state.extra! as McpRequestPrefill
              : null,
        ),
      ),
      GoRoute(
        // T-AP-G5 (PRD §10) — server-managed MCP catalog. Sibling of
        // the per-user "MCP servers" route above. Lists the fleet
        // reconciled by the T-AP-G3 reconciler and offers a one-tap
        // "Reload catalog" button that calls `POST /reload`.
        path: McpCatalogScreen.routePath,
        name: McpCatalogScreen.routeName,
        builder: (context, state) => const McpCatalogScreen(),
      ),
      GoRoute(
        // T-RC-8 (POCKETHANDS_REMOVE_COMMUNITY_AND_RECOMMENDED §134) —
        // wires the previously-dark "Recommended MCPs" screen. Reached
        // from the "Browse recommended" AppBar action on `My MCP servers`
        // (gated by `kRecommendedMcpsEnabled`) or by admin deep-link.
        path: GlobalMcpsScreen.routePath,
        name: GlobalMcpsScreen.routeName,
        builder: (context, state) => const GlobalMcpsScreen(),
      ),
      GoRoute(
        // T-RC-8 — the DBMCP per-project setup screen. The DBMCP row on
        // the Recommended screen routes its "Install" CTA here because
        // DBMCP is per-user-per-project (PRD §3.4), not a one-tap opt-in.
        path: DbmcpProjectsScreen.routePath,
        name: DbmcpProjectsScreen.routeName,
        builder: (context, state) => const DbmcpProjectsScreen(),
      ),
      GoRoute(
        // T-DW2 (Dynamic Workflows PRD §T-DW2 / §8) — the per-user bridge
        // credentials screen. The Dynamic Workflows row on the Recommended
        // screen links its "Set bridge credentials" action here so the
        // opted-in user can provision their own `~/.claude-workflows/
        // credentials` (endpoint + key) without the key ever touching the
        // app or another user.
        path: ClaudeWorkflowsCredsScreen.routePath,
        name: ClaudeWorkflowsCredsScreen.routeName,
        builder: (context, state) => const ClaudeWorkflowsCredsScreen(),
      ),
      GoRoute(
        // T-DW6 (Dynamic Workflows PRD §3.4) — the per-user "Dynamic
        // Workflow defaults" screen (decomposer/worker/synth model
        // overrides, default concurrency, default + max `maxAgents`). The
        // Dynamic Workflows row on the Recommended screen links its
        // "Dynamic Workflow defaults" action here. The max-workers ceiling
        // is the cost guardrail no Lane-A (LLM) or Lane-B (user) request
        // may exceed.
        path: DynamicWorkflowDefaultsScreen.routePath,
        name: DynamicWorkflowDefaultsScreen.routeName,
        builder: (context, state) => const DynamicWorkflowDefaultsScreen(),
      ),
      GoRoute(
        // M8 tracker line: "Theme toggle (System / Light / Dark) in
        // Settings → Server (see §7.8)" — PRD §7.7 navigation map
        // line `/settings/server → ServerConfigScreen`. This is the
        // ServerConfigScreen's first iter: only the Appearance row
        // is filled in today; base URL, accounts list, etc. are
        // future tracker items.
        path: ServerSettingsScreen.routePath,
        name: ServerSettingsScreen.routeName,
        builder: (context, state) => const ServerSettingsScreen(),
      ),
      GoRoute(
        // T-GL-F6 (GitLab linking PRD §1.2 / §7.7) — Settings →
        // Linked Providers. Reached from the "Linked Providers" tile
        // on `/settings/server`. Standalone path so deep links from
        // a future SnackBar (e.g. "GitLab link expired — tap to
        // re-link") can jump straight to the screen without going
        // through the Settings index.
        path: LinkedProvidersScreen.routePath,
        name: LinkedProvidersScreen.routeName,
        builder: (context, state) => const LinkedProvidersScreen(),
      ),
      GoRoute(
        // Phase 0 of POCKETHANDS_NAV_OVERHAUL.md — placeholder Settings
        // hub. The Home AppBar's gear icon pushes here so the four
        // previously-inline settings entries (LLM Profiles, Agent
        // Config Sync, Knowledge Health, MCP Catalog) can be removed
        // from the cramped AppBar without losing reachability. Ralph
        // replaces the screen body with the real hub in this PRD's
        // Phase 1–3 work.
        path: SettingsHubScreen.routePath,
        name: SettingsHubScreen.routeName,
        builder: (context, state) => const SettingsHubScreen(),
      ),
      GoRoute(
        // GOCODE_NOTIFY PRD §6.1 — "Connect a coding agent": mints a 6-digit
        // pairing code, shows the copyable `npx @gocode/notify` one-liner +
        // countdown, and polls `/notify/keys` to flip to a claimed success
        // state. Reached from the Settings hub's Notifications section.
        path: ConnectAgentScreen.routePath,
        name: ConnectAgentScreen.routeName,
        builder: (context, state) => const ConnectAgentScreen(),
      ),
      GoRoute(
        // GOCODE_NOTIFY PRD §6.2 — "Connected agents": lists the account's
        // connected coding agents (`GET /notify/keys`) and revokes any of
        // them (`DELETE /notify/keys/{id}`). Reached from the Settings hub's
        // Notifications section.
        path: ConnectedAgentsScreen.routePath,
        name: ConnectedAgentsScreen.routeName,
        builder: (context, state) => const ConnectedAgentsScreen(),
      ),
      GoRoute(
        // GOCODE_NOTIFY_ENHANCEMENT PRD §5.2 (T-A6) — the first-class GoCode
        // Notify settings surface. Reached in one tap from the promoted
        // "GoCode Notify" hub section and from the home-screen Notify chip.
        path: NotifySettingsScreen.routePath,
        name: NotifySettingsScreen.routeName,
        builder: (context, state) => const NotifySettingsScreen(),
      ),
      GoRoute(
        // FUTURE_PRD_IDE_CHAT_LINK — the list of IDE chats synced from the
        // user's computer via the optional @trygocode/sync companion. Reached
        // from the Notify settings "Sync my IDE chat" section.
        path: IdeChatsListScreen.routePath,
        name: IdeChatsListScreen.routeName,
        builder: (context, state) => const IdeChatsListScreen(),
      ),
      GoRoute(
        // FUTURE_PRD_IDE_CHAT_LINK — the read-only viewer for ONE synced IDE
        // chat. Also the deep-link target when an IDE notification carries a
        // linked `external_chat_id` (see push_notification_service.dart).
        path: ExternalIdeChatScreen.routePath,
        name: ExternalIdeChatScreen.routeName,
        builder: (context, state) => ExternalIdeChatScreen(
          externalChatId: state.pathParameters['id'] ?? '',
        ),
      ),
      GoRoute(
        // GOCODE_NOTIFY_ENHANCEMENT PRD §5.2 (T-A5/T-A6) — per-repo auto-push
        // overrides. Reachable by name now that the route is registered (the
        // Notify settings screen still pushes it via MaterialPageRoute too).
        path: NotifyProjectOverridesScreen.routePath,
        name: NotifyProjectOverridesScreen.routeName,
        builder: (context, state) => const NotifyProjectOverridesScreen(),
      ),
      GoRoute(
        // GoCode Project Settings PRD §5.1 — the Project Settings surface.
        // Reached two ways: from a project home (`project_detail_screen.dart`)
        // with a `repo` query param → per-repo override scope; and from the
        // Settings Hub's "Project defaults (global)" row with no params →
        // global defaults scope. `owner/repo` is passed as a query parameter
        // (not a path segment) for the same reason as ProjectDetailScreen: the
        // repo name contains a `/` that go_router would treat as a separator.
        // An absent/empty `repo` means the GLOBAL scope (repoKey == null).
        path: ProjectSettingsScreen.routePath,
        name: ProjectSettingsScreen.routeName,
        builder: (context, state) {
          final repo = state.uri.queryParameters['repo'];
          final label = state.uri.queryParameters['repoLabel'];
          return ProjectSettingsScreen(
            repoKey: (repo != null && repo.isNotEmpty) ? repo : null,
            repoLabel: (label != null && label.isNotEmpty) ? label : null,
          );
        },
      ),
      GoRoute(
        // Install Hub PRD §4, T4 — the TestFlight-style install list. `repo`
        // is a query parameter (not a path segment) for the same reason as
        // ProjectDetailScreen: GitHub repo names contain a `/` that go_router
        // would otherwise treat as a path separator.
        path: InstallHubScreen.routePath,
        name: InstallHubScreen.routeName,
        builder: (context, state) {
          final repo = state.uri.queryParameters['repo'] ?? '';
          final provider = state.uri.queryParameters['gitProvider'] ?? 'github';
          final ref = state.uri.queryParameters['ref'] ?? 'main';
          return InstallHubScreen(
            repoFullName: repo,
            gitProvider: provider,
            ref: ref,
          );
        },
      ),
      GoRoute(
        // T-AP-D3 (PRD §7) — wires the AgentConfigSyncScreen route so
        // the Settings entry can `goNamed` to it. The screen lets the
        // signed-in user import the portable subset of an
        // OpenHands-cloned repo (`.cursor/`, `.claude/`,
        // `pockethands/.openhands/microagents/`) into their per-user
        // namespace on the server.
        path: AgentConfigSyncScreen.routePath,
        name: AgentConfigSyncScreen.routeName,
        builder: (context, state) => const AgentConfigSyncScreen(),
      ),
      GoRoute(
        // Per-project agent-config view (2026-06-17 UX ask). Lists the
        // user's repos; each expands to show the rules/skills/MCP that
        // project declares in git, read live via the new
        // `/admin/agent-config/repo-preview` endpoint. Replaces the
        // single-repo AgentConfigSyncScreen as the Settings entry point
        // (that screen stays mounted above for deep links / the
        // import-from-chat flow).
        path: ProjectConfigsScreen.routePath,
        name: ProjectConfigsScreen.routeName,
        builder: (context, state) => const ProjectConfigsScreen(),
      ),
      GoRoute(
        // T21 (PRD §7.3) — "Sync from repo": pick a connected repo and
        // import its portable rules/skills/MCP via the same
        // `/api/v1/admin/agent-config/sync` endpoint, rendering the shared
        // T9 import-results summary (§7.4).
        path: RepoSyncImportScreen.routePath,
        name: RepoSyncImportScreen.routeName,
        builder: (context, state) => const RepoSyncImportScreen(),
      ),
      GoRoute(
        // T-AP-G8 (PRD §10) — Knowledge Store Health tile in Settings.
        // Sibling of the MCP Catalog + Agent Config Sync screens.
        // Surfaces the G7 endpoint's Obsidian + MemPalace reachability
        // and freshness so the user notices at a glance if sync goes
        // stale (Mac was off, launchd job didn't fire).
        path: KnowledgeHealthScreen.routePath,
        name: KnowledgeHealthScreen.routeName,
        builder: (context, state) => const KnowledgeHealthScreen(),
      ),
      GoRoute(
        // T-8 (Issue #9b) — the single "Memory" toggle. Reads/writes the
        // server-side per-user `memory_enabled` preference so the choice
        // survives reinstall. Reached from the Knowledge section of the
        // settings hub.
        path: MemoryScreen.routePath,
        name: MemoryScreen.routeName,
        builder: (context, state) => const MemoryScreen(),
      ),
      GoRoute(
        // M7 tracker line: "Share-sheet target for images (see §7.8)".
        // Routed to by the [ShareIntakeListener] (mounted under the
        // root MaterialApp) when the [shareIntakeServiceProvider]
        // emits a non-empty batch — either at cold-start (the OS
        // launched us via a SEND intent) or while we're already
        // foregrounded. Listed AFTER the auth redirect so an
        // unauthenticated user gets bounced to onboarding before
        // the screen renders (the staged images stay in
        // `pendingShareImagesProvider` and the redirect listener
        // re-routes here once sign-in completes).
        path: ShareIntakeScreen.routePath,
        name: ShareIntakeScreen.routeName,
        builder: (context, state) => const ShareIntakeScreen(),
      ),
      // T04 (PRD §6 Phase 1) — wire the five previously-orphaned Ralph
      // screens into go_router. Each takes a `projectId` (= conversation
      // id) as a path segment; conversation UUIDs are opaque strings with
      // no embedded `/`, so they are safe path segments (same trick as
      // `ChatScreen.routePath`). Entry points (status-strip affordances,
      // the `StreamOpened` slash-command branch, the app-bar overflow
      // menu) are wired by the sibling T05–T07 tracker items; this task
      // only registers the routes so those `goNamed(...)` calls resolve.
      GoRoute(
        path: RalphDashboardScreen.routePath,
        name: RalphDashboardScreen.routeName,
        builder: (context, state) {
          final projectId = state.pathParameters['projectId'] ?? '';
          // Remote Autopilot Launch §5 #2: an IDE-launched loop carries an
          // `?ide=<label>` query param so the dashboard (and the stream /
          // progress screens it opens) badge "Launched from <IDE>". Absent
          // for app/JWT-launched loops — the badge simply doesn't render.
          final ide = state.uri.queryParameters['ide'];
          final ideQuery = (ide != null && ide.isNotEmpty)
              ? <String, String>{'ide': ide}
              : const <String, String>{};
          // UX fix batch 2026-06-04 (#5): wire the dashboard's "Stream live",
          // "View report" and queue-strip actions to their (already-registered)
          // screens. Previously these callbacks were null, so the buttons fell
          // through to the "…not wired up yet" snackbar even though the screens
          // exist. All three take the same `:projectId` path segment.
          return RalphDashboardScreen(
            projectId: projectId,
            ideLabel: ide,
            onStreamLive: () => context.pushNamed(
              RalphStreamScreen.routeName,
              pathParameters: {'projectId': projectId},
              queryParameters: ideQuery,
            ),
            onViewReport: () => context.pushNamed(
              RalphProgressScreen.routeName,
              pathParameters: {'projectId': projectId},
              queryParameters: ideQuery,
            ),
            onOpenQueue: () => context.pushNamed(
              RalphQueueScreen.routeName,
              pathParameters: {'projectId': projectId},
            ),
          );
        },
      ),
      GoRoute(
        path: RalphStreamScreen.routePath,
        name: RalphStreamScreen.routeName,
        builder: (context, state) {
          final projectId = state.pathParameters['projectId'] ?? '';
          return RalphStreamScreen(
            projectId: projectId,
            ideLabel: state.uri.queryParameters['ide'],
          );
        },
      ),
      GoRoute(
        path: RalphProgressScreen.routePath,
        name: RalphProgressScreen.routeName,
        builder: (context, state) {
          final projectId = state.pathParameters['projectId'] ?? '';
          return RalphProgressScreen(
            projectId: projectId,
            ideLabel: state.uri.queryParameters['ide'],
          );
        },
      ),
      GoRoute(
        path: RalphQueueScreen.routePath,
        name: RalphQueueScreen.routeName,
        builder: (context, state) {
          final projectId = state.pathParameters['projectId'] ?? '';
          return RalphQueueScreen(projectId: projectId);
        },
      ),
      GoRoute(
        path: RalphArchivesScreen.routePath,
        name: RalphArchivesScreen.routeName,
        builder: (context, state) {
          final projectId = state.pathParameters['projectId'] ?? '';
          return RalphArchivesScreen(projectId: projectId);
        },
      ),
    ],
  );
});

/// `ChangeNotifier` adapter so go_router can re-run `redirect` whenever
/// either the auth state OR the onboarding-completion flag changes.
/// The step-4 "Finish setup" path flips
/// [onboardingCompletedProvider]; without subscribing to it here the
/// signed-in-but-mid-wizard user would stay stranded on `/onboarding`
/// until they manually tapped something else.
class _AuthRouterListenable extends ChangeNotifier {
  _AuthRouterListenable(Ref ref) {
    _authSub = ref.listen<AsyncValue<dynamic>>(
      authControllerProvider,
      (_, _) => notifyListeners(),
    );
    _onboardingSub = ref.listen<bool>(
      onboardingCompletedProvider,
      (_, _) => notifyListeners(),
    );
  }

  late final ProviderSubscription<AsyncValue<dynamic>> _authSub;
  late final ProviderSubscription<bool> _onboardingSub;

  @override
  void dispose() {
    _authSub.close();
    _onboardingSub.close();
    super.dispose();
  }
}

class GoCodeApp extends ConsumerStatefulWidget {
  const GoCodeApp({super.key});

  @override
  ConsumerState<GoCodeApp> createState() => _GoCodeAppState();
}

class _GoCodeAppState extends ConsumerState<GoCodeApp> {
  StreamSubscription<List<PickedAttachment>>? _shareIntakeSub;
  StreamSubscription<void>? _authExpiredSub;
  ProviderSubscription<AsyncValue<Account?>>? _fcmAuthSub;

  @override
  void initState() {
    super.initState();
    // Mount the BackgroundLifecycleNotifier so the M5 background
    // polling service learns about real `AppLifecycleState` changes
    // (paused/hidden/resumed). The notifier registers itself as a
    // `WidgetsBindingObserver` on `attach()`; the Provider's
    // `onDispose` calls `detach()` when the ProviderScope tears
    // down. Tests that pump a fresh `GoCodeApp` get a fresh
    // notifier; tests that override `appLifecycleStateProvider`
    // directly bypass this layer entirely.
    ref.read(backgroundLifecycleNotifierProvider).attach();

    // T-C9 offline outbox: mount the OutboxFlushController so its triggers go
    // live for the session — it drains any prompts queued offline once on app
    // start and again on every offline→online edge (PRD §4.6). Reading it here
    // is enough to build the Notifier; it self-wires its connectivity listener.
    ref.read(outboxFlushControllerProvider);

    // M8 tracker line: "4-step first-run onboarding wizard replacing
    // bare ServerConfigScreen". Read the persisted completion flag on
    // cold start so a returning user (who finished the wizard on a
    // previous launch) bypasses `/onboarding` even though the
    // in-memory default of [onboardingCompletedProvider] is `false`.
    // Fire-and-forget — the router redirect's first pass uses the
    // safe default and the `refreshListenable` re-runs once the
    // bootstrap completes, swapping the user onto HomeScreen if the
    // persisted flag was `true`.
    // ignore: discarded_futures
    ref
        .read(onboardingCompletionControllerProvider.notifier)
        .bootstrap();

    // M7 tracker line: "Share-sheet target for images (see §7.8)".
    // Wire the [ShareIntakeService] into the router so cold-start
    // share intents AND warm-share intents both surface in the
    // intake screen. The listener is the only mount-point — once
    // it stages images via `pendingShareImagesProvider` and
    // navigates, the intake screen and its downstream chat-drain
    // effect take over.
    //
    // Stub-impl note: `SystemShareIntakeService` currently returns
    // no images and emits no stream events (see service header for
    // why — the platform plugin requires a Rust / Xcode toolchain
    // unavailable to the Ralph sandbox). So this listener is a
    // no-op in production today; it becomes alive the moment a
    // future iter swaps in the real plugin impl. Tests inject a
    // fake via `shareIntakeServiceProvider.overrideWithValue(...)`
    // and exercise both code paths today.
    // T-OH-F2 — background access-token refresh (PRD §1.3 Fix C). Mirrors
    // the fire-and-forget hooks above: start the refresh service so a
    // near-expiry access JWT is silently renewed before the user hits a
    // 401. When the refresh endpoint itself returns 401 the refresh token
    // is dead — we listen for that and flush the auth controller so the
    // router redirect sends the user back to sign-in. `start()` is
    // synchronous and non-blocking (PRD F2 "MUST NOT block app startup").
    //
    // Skipped under `flutter test` (same guard `main.dart` uses for the
    // Marionette binding): the 6h `Timer.periodic` would otherwise outlive
    // the widget tree in the 24 widget tests that pump this app. The
    // service's own unit tests in `test/features/auth/refresh_service_test.dart`
    // exercise the logic directly; the live wiring is covered by the
    // T-OH-F2 emulator smoke test.
    if (!Platform.environment.containsKey('FLUTTER_TEST')) {
      final refreshService = ref.read(refreshServiceProvider);
      _authExpiredSub = refreshService.onAuthExpired.listen((_) {
        if (!mounted) return;
        ref.read(authControllerProvider.notifier).markSignedOut();
      });
      refreshService.start();

      // Phase 7 tracker line: bind the FCM device-token lifecycle to the
      // auth lifecycle. On sign-in (incl. a cold-start that resolves to an
      // already-signed-in account: AsyncLoading → AsyncData(account)) ask
      // for push permission, register the token with the server, and wire
      // token-refresh; on sign-out (AsyncData(account) → AsyncData(null),
      // whether user-initiated, a 401, or a bootstrap rejection) unregister
      // the token so the logged-out device stops receiving the previous
      // account's pushes. The previous account's JWT is read from the
      // transition's `prev` value (the active pointer is already cleared by
      // sign-out time). On iOS / web / any platform without a configured
      // Firebase project the injected service is the no-op stub, so these
      // calls are harmless; `wireTokenRefresh` runs only on the real impl
      // (gated inside the coordinator). Skipped under `flutter test`
      // alongside the other live services so widget tests don't fire
      // network requests.
      final fcmCoordinator = ref.read(fcmLifecycleCoordinatorProvider);
      _fcmAuthSub = ref.listenManual<AsyncValue<Account?>>(
        authControllerProvider,
        (prev, next) {
          final prevAccount = prev?.value;
          final nextAccount = next.value;
          if (prevAccount == null && nextAccount != null) {
            unawaited(fcmCoordinator.onSignedIn());
          } else if (prevAccount != null && nextAccount == null) {
            unawaited(fcmCoordinator.onSignedOut(jwt: prevAccount.jwt));
            // T-C10 sign-out cache wipe (PRD §4.4 / §5): erase the signed-out
            // account's cached chats/repos/events/profiles/settings + outbox so
            // re-launching offline shows onboarding, never the previous user's
            // stale data. Fires for every sign-out variant that flips auth →
            // null: explicit logout, a 401 from the interceptor, etc. The
            // account_id is `prevAccount.userId` (= `github:<id>`); the active
            // pointer is already cleared by sign-out time, so we read it from the
            // transition's prev value. Best-effort + fire-and-forget.
            unawaited(
              ref.read(cacheMaintenanceProvider).wipeAccount(prevAccount.userId),
            );
          }
        },
      );
      // Cold-start race fix: `listenManual` only fires on auth-state
      // TRANSITIONS that happen AFTER it attaches. When the app cold-starts
      // already-signed-in, the auth controller can resolve to
      // AsyncData(account) BEFORE this listener is wired (bootstrap reads the
      // persisted JWT synchronously-enough), so no transition is observed and
      // `onSignedIn()` — which registers the FCM device token with the server —
      // never runs. This is why a session that was already logged in before FCM
      // shipped showed 0 registered tokens. Fire it once eagerly here if we're
      // ALREADY signed in at attach time; `onSignedIn()` is idempotent
      // (`_registered` guard + idempotent server upsert), so the belt-and-braces
      // double-call with the transition path is harmless.
      final currentAccount = ref.read(authControllerProvider).value;
      if (currentAccount != null) {
        unawaited(fcmCoordinator.onSignedIn());
        // T-C10 opportunistic launch eviction (PRD §4.4 R5): TTL-drop content
        // older than 7d + enforce the conversation/event LRU caps for the
        // signed-in account, bounding DB growth on a heavy user. Fire-and-forget
        // off the launch path — it never blocks startup and swallows DB errors.
        unawaited(
          ref
              .read(cacheMaintenanceProvider)
              .evictStaleAndOverflow(currentAccount.userId),
        );
        // T-C11 bootstrap cache warm-up (PRD §5 / §9 DoD): open the cache DB and
        // pull this account's recent chats / projects / active profile into the
        // page cache during launch so Home paints from a warm cache on the first
        // frame after splash (no cold-open spinner; navigation snappier on warm
        // cache). Fire-and-forget off the launch path — each repo warm is
        // time-bounded and swallows its own DB errors, so it never blocks
        // startup. `userId` is the `github:<id>` account scope.
        unawaited(
          ref.read(cacheWarmerProvider).warm(currentAccount.userId),
        );
      }
    }

    final share = ref.read(shareIntakeServiceProvider);
    _shareIntakeSub = share.incomingImages.listen((batch) {
      if (!mounted || batch.isEmpty) return;
      _stageAndRouteToIntake(batch);
    });
    // Cold-start path: drain whatever the OS launched us with.
    // Fired on a post-frame callback so the router has finished
    // its first build and `context` is wired up.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted) return;
      final initial = await share.initialImages();
      if (!mounted || initial.isEmpty) return;
      _stageAndRouteToIntake(initial);
    });
  }

  void _stageAndRouteToIntake(List<PickedAttachment> batch) {
    // Stage the images for the intake screen and route. The router
    // redirect ensures an unauthenticated user lands on /onboarding
    // first; the staged images stay live in the provider so the
    // next route-change after sign-in (triggered by the auth
    // controller's `refreshListenable`) lets the listener re-route
    // here. Until then the images sit safely in
    // `pendingShareImagesProvider`.
    ref.read(pendingShareImagesProvider.notifier).state = batch;
    final router = ref.read(goRouterProvider);
    router.goNamed(ShareIntakeScreen.routeName);
  }

  @override
  void dispose() {
    _shareIntakeSub?.cancel();
    _shareIntakeSub = null;
    _authExpiredSub?.cancel();
    _authExpiredSub = null;
    _fcmAuthSub?.close();
    _fcmAuthSub = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final router = ref.watch(goRouterProvider);
    // M8 tracker line: "Theme toggle (System / Light / Dark) in
    // Settings → Server (see §7.8)". The provider seeds with
    // [kDefaultThemeMode] (= dark) while the persisted value is
    // loading from `shared_preferences` on cold start, preserving
    // the PRD §6.1 "dark by default — this is a developer tool,
    // not a wellness app" invariant across the first frame.
    final themeMode = ref.watch(themeModeProvider);
    // M8 tracker line: "FCM integration for push when agent
    // finishes / errors / needs input". Mounting the listener
    // here (under the ProviderScope, above MaterialApp.router)
    // keeps it alive for the whole session; it's a pure side-
    // effect host so wrapping MaterialApp.router with it doesn't
    // affect the visual tree. See [PushNotificationListener] for
    // the suppress-when-foregrounded contract.
    return PushNotificationListener(
      child: MaterialApp.router(
      title: 'GoCode',
      themeMode: themeMode,
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.deepPurple),
      ),
      darkTheme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        colorScheme: ColorScheme.fromSeed(
          seedColor: Colors.deepPurple,
          brightness: Brightness.dark,
        ),
      ),
      routerConfig: router,
      ),
    );
  }
}

/// Parses the `?group=` query param on the provider-picker route (T-F4)
/// into an [LlmProviderGroup], or null when absent/unknown (→ show all
/// groups). Tolerant by design: a stale/typo'd value degrades to the full
/// picker rather than throwing on navigation.
LlmProviderGroup? _providerGroupFromId(String? id) {
  if (id == null || id.isEmpty) return null;
  for (final group in LlmProviderGroup.values) {
    if (group.name == id) return group;
  }
  return null;
}
