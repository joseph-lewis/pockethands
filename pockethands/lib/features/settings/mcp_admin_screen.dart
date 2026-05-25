// Settings → Global MCPs — the admin-only "Server resources" view.
// T-AP2-FL3, PRD §6.6.
//
// PRD §6.6 gives the server admin (joseph-lewis) an extra read-only
// section at the bottom of the Global MCPs screen:
//
//   ┌─────────────────────────────────────────────┐
//   │  Admin — Server resources                   │
//   │  ──────                                     │
//   │  Sentinel    1 user opted in                │
//   │  …                                          │
//   │  DBMCP       1 user, 2 projects             │
//   │  Marionette  0 users opted in               │
//   │  Disk used by per-user MCP data: 1.62 GB    │
//   │  [ Open reconciler log ]                    │
//   └─────────────────────────────────────────────┘
//
// It is HIDDEN for non-admin users. There is no `is_admin` field on a
// user-info response — admin-ness is defined entirely by the gate on
// `GET /api/admin/mcp_state.json` (T-AP2-API6): 200 → admin, 403 →
// authenticated non-admin. [McpAdminService] turns that into an
// [AdminStateResult]; [McpAdminSection] renders the section only on
// [AdminStateOk] and collapses to nothing on [AdminStateForbidden] /
// [AdminStateUnauthorized] — so the section is genuinely invisible to
// anyone who is not the admin.
//
// Two public widgets ship here:
//   - [McpAdminSection] — the embeddable section. Drop it at the
//     bottom of the Global MCPs screen (a later wiring task); for a
//     non-admin it is a zero-size widget, exactly the §6.6 "hidden"
//     behaviour.
//   - [McpAdminScreen] — a standalone Scaffold wrapper around the
//     section, for direct routing / testing.
//
// Deliberate scope cuts (NOT in T-AP2-FL3):
//   - Wiring the section into `global_mcps_screen.dart` or app routing
//     — no Settings entry-point task is in scope (same call FL1/FL2
//     made). `routePath` / `routeName` are exposed for that later task.
//   - A real reconciler-log viewer — PRD §6.6's "[ Open reconciler
//     log ]" opens the Part-1 log catalog (T-AP-G3); no log-viewer
//     screen exists, so the button is present (mockup parity) but
//     reports that the viewer is not available yet.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/server/server_config.dart';
import 'global_mcps_screen.dart' show GlobalMcpCatalogEntry, kGlobalMcpCatalog;
import 'mcp_admin_service.dart';

// ─── Screen state controller ─────────────────────────────────────────

/// Which view the admin section is in. [admin] is the only phase that
/// renders the section; every other phase hides it (or shows a small
/// inline state on the standalone screen).
enum McpAdminPhase { loading, admin, notAdmin, unauthorized, error }

@immutable
class McpAdminScreenState {
  const McpAdminScreenState({
    this.phase = McpAdminPhase.loading,
    this.data,
    this.errorMessage,
  });

  final McpAdminPhase phase;

  /// The server-resources snapshot — non-null only when [phase] is
  /// [McpAdminPhase.admin].
  final McpAdminState? data;

  /// Human-readable failure reason — non-null only when [phase] is
  /// [McpAdminPhase.error].
  final String? errorMessage;
}

class McpAdminController extends StateNotifier<McpAdminScreenState> {
  McpAdminController({required Ref ref})
      : _ref = ref,
        super(const McpAdminScreenState());

  final Ref _ref;

  Future<void> refresh() async {
    state = const McpAdminScreenState();
    final service = _ref.read(mcpAdminServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final r = await service.getAdminState(baseUrl: baseUrl);
    if (!mounted) return;
    switch (r) {
      case AdminStateOk(:final state):
        this.state = McpAdminScreenState(
          phase: McpAdminPhase.admin,
          data: state,
        );
      case AdminStateForbidden():
        // The definitive `is_admin == false` answer — hide the section.
        state = const McpAdminScreenState(phase: McpAdminPhase.notAdmin);
      case AdminStateUnauthorized():
        state = const McpAdminScreenState(phase: McpAdminPhase.unauthorized);
      case AdminStateError(:final message):
        state = McpAdminScreenState(
          phase: McpAdminPhase.error,
          errorMessage: message,
        );
    }
  }
}

final mcpAdminControllerProvider = StateNotifierProvider.autoDispose<
    McpAdminController, McpAdminScreenState>((ref) {
  final c = McpAdminController(ref: ref);
  // ignore: discarded_futures
  c.refresh();
  return c;
});

// ─── Standalone screen ───────────────────────────────────────────────

/// Standalone Scaffold wrapper around [McpAdminSection] — handy for
/// direct routing and for the widget test. The section embeds equally
/// well at the bottom of the Global MCPs screen.
class McpAdminScreen extends ConsumerWidget {
  const McpAdminScreen({super.key});

  /// Route path — a future Settings entry point links here.
  static const String routePath = '/settings/mcp-admin';
  static const String routeName = 'mcp-admin';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ctrl = ref.read(mcpAdminControllerProvider.notifier);
    final state = ref.watch(mcpAdminControllerProvider);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Admin'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed:
                state.phase == McpAdminPhase.loading ? null : ctrl.refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: ctrl.refresh,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.symmetric(vertical: 8),
          children: const [McpAdminSection()],
        ),
      ),
    );
  }
}

// ─── Embeddable admin section ────────────────────────────────────────

/// The PRD §6.6 "Admin — Server resources" section.
///
/// Renders the resources card ONLY when the caller is the server admin
/// ([McpAdminPhase.admin]). For a non-admin ([McpAdminPhase.notAdmin])
/// or a signed-out caller ([McpAdminPhase.unauthorized]) it is a
/// zero-size widget — the section is invisible, exactly as §6.6
/// requires ("Hidden for non-admin users"). A load error shows a small
/// inline notice so an admin knows the dashboard failed to refresh.
class McpAdminSection extends ConsumerWidget {
  const McpAdminSection({super.key});

  /// Key on the resources card — present iff the caller is an admin.
  /// Tests assert on it for the shown / hidden distinction.
  static const ValueKey<String> cardKey = ValueKey('mcp-admin-section');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(mcpAdminControllerProvider);
    switch (state.phase) {
      case McpAdminPhase.loading:
        return const Padding(
          padding: EdgeInsets.symmetric(vertical: 24),
          child: Center(
            child: SizedBox(
              width: 24,
              height: 24,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
        );
      case McpAdminPhase.notAdmin:
      case McpAdminPhase.unauthorized:
        // Not an admin (or not signed in) — the section does not exist
        // for this user. A zero-size widget keeps it embeddable at the
        // bottom of any screen with no visible trace.
        return const SizedBox.shrink();
      case McpAdminPhase.error:
        return _AdminLoadFailed(message: state.errorMessage ?? 'Unknown error.');
      case McpAdminPhase.admin:
        return _AdminResourcesCard(state: state.data!);
    }
  }
}

// ─── Resources card (the admin path) ─────────────────────────────────

class _AdminResourcesCard extends StatelessWidget {
  const _AdminResourcesCard({required this.state});

  final McpAdminState state;

  /// Display name + icon for a catalog MCP. Falls back to a
  /// title-cased name + a generic icon for an MCP that is no longer in
  /// the UI catalog (an orphan opt-in — the admin still needs to see
  /// it, per the API6 handler's `setdefault` behaviour).
  static GlobalMcpCatalogEntry? _catalogEntry(String name) {
    for (final e in kGlobalMcpCatalog) {
      if (e.name == name) return e;
    }
    return null;
  }

  static String _titleCase(String name) {
    if (name.isEmpty) return name;
    return name[0].toUpperCase() + name.substring(1);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    return Card(
      key: McpAdminSection.cardKey,
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.admin_panel_settings_outlined,
                    color: scheme.primary),
                const SizedBox(width: 10),
                Text(
                  'Admin — Server resources',
                  style: theme.textTheme.titleMedium,
                ),
              ],
            ),
            const SizedBox(height: 4),
            Text(
              'Read-only. Opt-in counts for every user — never their '
              'data (PRD §6.6).',
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const Divider(height: 20),
            for (final row in state.mcps)
              _AdminMcpRow(
                row: row,
                entry: _catalogEntry(row.name),
                fallbackName: _titleCase(row.name),
              ),
            const Divider(height: 20),
            Row(
              children: [
                Icon(Icons.sd_storage_outlined,
                    size: 20, color: scheme.onSurfaceVariant),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Disk used by per-user MCP data',
                    style: theme.textTheme.bodyMedium,
                  ),
                ),
                Text(
                  state.diskUsageHuman,
                  key: const ValueKey('mcp-admin-disk-usage'),
                  style: theme.textTheme.titleSmall,
                ),
              ],
            ),
            const SizedBox(height: 8),
            Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                key: const ValueKey('mcp-admin-reconciler-log'),
                onPressed: () => _onOpenReconcilerLog(context),
                icon: const Icon(Icons.receipt_long_outlined, size: 18),
                label: const Text('Open reconciler log'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  void _onOpenReconcilerLog(BuildContext context) {
    // PRD §6.6 links this to the Part-1 reconciler log catalog
    // (T-AP-G3). No in-app log viewer exists yet — a later task wires
    // it; until then the button reports that plainly rather than
    // dead-ending silently.
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      const SnackBar(
        content: Text('Reconciler log viewer is not available yet.'),
      ),
    );
  }
}

class _AdminMcpRow extends StatelessWidget {
  const _AdminMcpRow({
    required this.row,
    required this.entry,
    required this.fallbackName,
  });

  final McpAdminMcpRow row;
  final GlobalMcpCatalogEntry? entry;
  final String fallbackName;

  /// "1 user opted in" / "3 users opted in"; the DBMCP row also folds
  /// in the project total (PRD §6.6 — "DBMCP  1 user, 2 projects").
  String _summary() {
    final users = row.usersOptedIn;
    final userPart =
        users == 1 ? '1 user opted in' : '$users users opted in';
    final projects = row.totalProjects;
    if (projects != null) {
      final projectPart =
          projects == 1 ? '1 project' : '$projects projects';
      // "1 user, 2 projects" when anyone is opted in; otherwise just
      // the (zero) user count reads cleaner on its own.
      if (users > 0) {
        final shortUser = users == 1 ? '1 user' : '$users users';
        return '$shortUser, $projectPart';
      }
    }
    return userPart;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final hasUsers = row.userIds.isNotEmpty;

    return Padding(
      key: ValueKey('mcp-admin-row-${row.name}'),
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            entry?.icon ?? Icons.extension_outlined,
            size: 20,
            color: scheme.primary,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  entry?.displayName ?? fallbackName,
                  style: theme.textTheme.titleSmall,
                ),
                if (hasUsers)
                  Text(
                    row.userIds.join(', '),
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: scheme.onSurfaceVariant),
                  ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text(
            _summary(),
            style: theme.textTheme.bodyMedium,
          ),
        ],
      ),
    );
  }
}

// ─── Error state ─────────────────────────────────────────────────────

class _AdminLoadFailed extends StatelessWidget {
  const _AdminLoadFailed({required this.message});
  final String message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Card(
      key: const ValueKey('mcp-admin-error'),
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Icon(Icons.error_outline, color: scheme.error),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    "Couldn't load server resources",
                    style: theme.textTheme.titleSmall,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    message,
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: scheme.onSurfaceVariant),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
