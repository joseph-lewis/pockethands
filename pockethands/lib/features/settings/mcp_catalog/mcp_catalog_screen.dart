// MCP catalog screen — PocketHands Phase G, T-AP-G5.
//
// Lists the global MCP catalog (managed by the server-side reconciler
// from T-AP-G3) with a running/stopped dot per entry. A full-width
// "Reload catalog" button at the top calls `POST /reload`, displays a
// progress indicator while the reconcile runs, and then renders the
// returned ReconcileReport summary (built / started / unchanged /
// failures). Tapping a row pushes the entry detail screen with the
// per-entry build + runtime logs (T-AP-G5 third file).
//
// Pattern follows `mcp_global_screen.dart` (M6 — per-user MCP servers
// screen): same StateNotifier + sealed-result + ListView shape so the
// two screens feel like siblings in the Settings drawer.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/server/server_config.dart';
import 'mcp_catalog_entry_detail_screen.dart';
import 'mcp_catalog_service.dart';

// ─── List state controller ────────────────────────────────────────

@immutable
class McpCatalogState {
  const McpCatalogState({
    this.isLoading = false,
    this.isReloading = false,
    this.entries = const <McpCatalogEntry>[],
    this.catalogErrors = const <String>[],
    this.lastReport,
    this.unauthorized = false,
    this.lastError,
  });

  /// True while `GET /api/v1/admin/mcp-catalog` is in flight.
  final bool isLoading;

  /// True while `POST /reload` is in flight. The reconcile can take
  /// minutes; the UI shows a banner with a progress indicator while
  /// this is set so the user knows the server hasn't hung.
  final bool isReloading;

  /// Last-fetched catalog list, alphabetical.
  final List<McpCatalogEntry> entries;

  /// Top-level catalog YAML errors (rare). Non-empty means at least
  /// one `.yml` in the catalog dir failed to validate.
  final List<String> catalogErrors;

  /// Most recent ReconcileReport — set after a `/reload` returns, null
  /// before the first reload of this session.
  final ReconcileReport? lastReport;

  /// 401/403 observed on the last call.
  final bool unauthorized;

  /// Most recent error message (null after a successful refresh).
  final String? lastError;

  McpCatalogState copyWith({
    bool? isLoading,
    bool? isReloading,
    List<McpCatalogEntry>? entries,
    List<String>? catalogErrors,
    ReconcileReport? lastReport,
    bool? unauthorized,
    String? lastError,
    bool clearLastError = false,
    bool clearLastReport = false,
  }) {
    return McpCatalogState(
      isLoading: isLoading ?? this.isLoading,
      isReloading: isReloading ?? this.isReloading,
      entries: entries ?? this.entries,
      catalogErrors: catalogErrors ?? this.catalogErrors,
      lastReport: clearLastReport ? null : (lastReport ?? this.lastReport),
      unauthorized: unauthorized ?? this.unauthorized,
      lastError: clearLastError ? null : (lastError ?? this.lastError),
    );
  }
}

class McpCatalogController extends StateNotifier<McpCatalogState> {
  McpCatalogController({required Ref ref})
      : _ref = ref,
        super(const McpCatalogState());

  final Ref _ref;

  Future<void> refresh() async {
    state = state.copyWith(isLoading: true, clearLastError: true);
    final service = _ref.read(mcpCatalogServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final r = await service.list(baseUrl: baseUrl);
    if (!mounted) return;
    switch (r) {
      case ListCatalogOk(:final entries, :final catalogErrors):
        state = state.copyWith(
          isLoading: false,
          unauthorized: false,
          entries: entries,
          catalogErrors: catalogErrors,
        );
      case ListCatalogUnauthorized():
        state = state.copyWith(
          isLoading: false,
          unauthorized: true,
          lastError: 'Your session expired. Please sign in again.',
        );
      case ListCatalogError(:final message):
        state = state.copyWith(isLoading: false, lastError: message);
    }
  }

  Future<ReloadCatalogResult> reload() async {
    state = state.copyWith(
      isReloading: true,
      clearLastError: true,
      clearLastReport: true,
    );
    final service = _ref.read(mcpCatalogServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final r = await service.reload(baseUrl: baseUrl);
    if (!mounted) return r;
    switch (r) {
      case ReloadCatalogOk(:final report):
        state = state.copyWith(
          isReloading: false,
          unauthorized: false,
          lastReport: report,
        );
        // Refresh the entry list so green/red dots reflect the new
        // post-reconcile state. Fire-and-forget — the UI shows the
        // report immediately regardless.
        // ignore: discarded_futures
        refresh();
      case ReloadCatalogUnauthorized():
        state = state.copyWith(
          isReloading: false,
          unauthorized: true,
          lastError: 'Your session expired. Please sign in again.',
        );
      case ReloadCatalogError(:final message):
        state = state.copyWith(isReloading: false, lastError: message);
    }
    return r;
  }
}

final mcpCatalogControllerProvider = StateNotifierProvider.autoDispose<
    McpCatalogController, McpCatalogState>((ref) {
  final c = McpCatalogController(ref: ref);
  // ignore: discarded_futures
  c.refresh();
  return c;
});

// ─── Screen ───────────────────────────────────────────────────────

class McpCatalogScreen extends ConsumerWidget {
  const McpCatalogScreen({super.key});

  /// Route path — registered in `app.dart`. Stable so future deep
  /// links survive a Settings drawer refactor.
  static const String routePath = '/settings/mcp-catalog';
  static const String routeName = 'mcp-catalog';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(mcpCatalogControllerProvider);
    final ctrl = ref.read(mcpCatalogControllerProvider.notifier);

    Widget body;
    if (state.isLoading && state.entries.isEmpty && state.lastReport == null) {
      body = ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [
          SizedBox(height: 120),
          Center(child: CircularProgressIndicator()),
          SizedBox(height: 16),
          Center(child: Text('Loading server resources…')),
        ],
      );
    } else if (state.unauthorized) {
      body = ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [SizedBox(height: 96), _Unauthorized()],
      );
    } else if (state.lastError != null &&
        state.entries.isEmpty &&
        state.lastReport == null) {
      body = ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          const SizedBox(height: 96),
          _LoadFailed(message: state.lastError!, onRetry: ctrl.refresh),
        ],
      );
    } else {
      body = ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.symmetric(vertical: 8),
        children: [
          const _AdminSubtitle(),
          _ReloadBanner(
            isReloading: state.isReloading,
            report: state.lastReport,
            onPressed:
                state.isReloading ? null : () => _onReload(context, ctrl),
          ),
          if (state.catalogErrors.isNotEmpty)
            _CatalogErrorsBanner(errors: state.catalogErrors),
          if (state.lastError != null && state.lastReport == null) ...[
            _ErrorBanner(message: state.lastError!),
          ],
          const Divider(height: 1),
          if (state.entries.isEmpty)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 48),
              child: _EmptyState(),
            )
          else
            ...state.entries.expand(
              (e) => [
                _EntryTile(
                  entry: e,
                  onTap: () => _openDetail(context, e),
                ),
                const Divider(height: 1),
              ],
            ),
        ],
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('Server resources (admin)'),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed:
                state.isLoading || state.isReloading ? null : ctrl.refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: ctrl.refresh,
        child: body,
      ),
    );
  }

  Future<void> _onReload(
    BuildContext context,
    McpCatalogController ctrl,
  ) async {
    final r = await ctrl.reload();
    if (!context.mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    switch (r) {
      case ReloadCatalogOk(:final report):
        final msg = report.hasErrors
            ? 'Reload finished with ${report.errorCount} error'
                '${report.errorCount == 1 ? '' : 's'}.'
            : 'Reload complete — ${report.started.length} '
                'service${report.started.length == 1 ? '' : 's'} running.';
        messenger?.showSnackBar(SnackBar(content: Text(msg)));
      case ReloadCatalogUnauthorized():
        messenger?.showSnackBar(
          const SnackBar(
            content: Text('Your session expired. Please sign in again.'),
          ),
        );
      case ReloadCatalogError(:final message):
        messenger?.showSnackBar(SnackBar(content: Text(message)));
    }
  }

  void _openDetail(BuildContext context, McpCatalogEntry entry) {
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => McpCatalogEntryDetailScreen(entry: entry),
      ),
    );
  }
}

// ─── Reload banner ────────────────────────────────────────────────

class _ReloadBanner extends StatelessWidget {
  const _ReloadBanner({
    required this.isReloading,
    required this.report,
    required this.onPressed,
  });

  final bool isReloading;
  final ReconcileReport? report;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          FilledButton.icon(
            key: const ValueKey('mcp-catalog-reload'),
            onPressed: onPressed,
            icon: isReloading
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                    ),
                  )
                : const Icon(Icons.cloud_sync),
            label: Text(isReloading ? 'Reloading…' : 'Reload catalog'),
          ),
          if (isReloading)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                'Reconcile is running on the server — building images '
                'and restarting changed containers. This can take '
                'several minutes.',
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
          if (!isReloading && report != null) ...[
            const SizedBox(height: 12),
            _ReportSummary(report: report!),
          ],
        ],
      ),
    );
  }
}

class _ReportSummary extends StatelessWidget {
  const _ReportSummary({required this.report});

  final ReconcileReport report;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final valid = report.validEntries;
    final lines = <Widget>[
      _line(
        context,
        Icons.check_circle_outline,
        scheme.primary,
        'Catalog valid: $valid '
        'entr${valid == 1 ? 'y' : 'ies'} '
        '(${report.durationSeconds.toStringAsFixed(1)} s)',
      ),
      if (report.built.isNotEmpty)
        _line(
          context,
          Icons.build_outlined,
          scheme.primary,
          'Built: ${report.built.join(', ')}',
        ),
      if (report.pulled.isNotEmpty)
        _line(
          context,
          Icons.download_outlined,
          scheme.primary,
          'Pulled: ${report.pulled.join(', ')}',
        ),
      if (report.started.isNotEmpty)
        _line(
          context,
          Icons.play_arrow_outlined,
          scheme.primary,
          'Started: ${report.started.join(', ')}',
        ),
      if (report.unchanged.isNotEmpty)
        _line(
          context,
          Icons.pause_circle_outline,
          scheme.onSurfaceVariant,
          'Unchanged: ${report.unchanged.join(', ')}',
        ),
      if (report.buildFailed.isNotEmpty)
        _line(
          context,
          Icons.error_outline,
          scheme.error,
          'Build failed: ${report.buildFailed.keys.join(', ')}',
        ),
      if (report.validationErrors.isNotEmpty)
        _line(
          context,
          Icons.warning_amber_outlined,
          scheme.error,
          'Validation errors: ${report.validationErrors.length}',
        ),
      if (report.runtimeErrors.isNotEmpty)
        _line(
          context,
          Icons.error_outline,
          scheme.error,
          'Runtime errors: ${report.runtimeErrors.length}',
        ),
    ];

    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Last reload report',
            style: theme.textTheme.titleSmall,
          ),
          const SizedBox(height: 6),
          ...lines,
          if (report.buildFailed.isNotEmpty) ...[
            const SizedBox(height: 8),
            ...report.buildFailed.entries.map(
              (e) => Padding(
                padding: const EdgeInsets.only(left: 24, bottom: 4),
                child: Text(
                  '${e.key}: ${e.value}',
                  style: theme.textTheme.bodySmall?.copyWith(
                    fontFamily: 'monospace',
                    fontFamilyFallback: const [
                      'Menlo',
                      'Consolas',
                      'Courier',
                    ],
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _line(
    BuildContext context,
    IconData icon,
    Color iconColor,
    String text,
  ) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: iconColor),
          const SizedBox(width: 8),
          Expanded(
            child: Text(text, style: theme.textTheme.bodyMedium),
          ),
        ],
      ),
    );
  }
}

// ─── Row tile ─────────────────────────────────────────────────────

/// Display label for the status chip (T-MP-7). Prefers the server-curated
/// `statusLabel`; falls back to a client-side derivation (mirrors the
/// server's `_status_label`, T-MP-4) when an entry was constructed without
/// the parser (e.g. in tests). Kept local so the screen doesn't reach into
/// `McpCatalogService.deriveStatusLabel`, which is `@visibleForTesting`.
String _statusLabelFor(McpCatalogEntry entry) {
  final label = entry.statusLabel;
  if (label != null) return label;
  if (entry.disabled) return 'disabled';
  final s = entry.status.trim().toLowerCase();
  if (s.startsWith('up')) return 'active';
  if (s.startsWith('restarting')) return 'restarting';
  return 'inactive';
}

class _EntryTile extends StatelessWidget {
  const _EntryTile({required this.entry, required this.onTap});

  final McpCatalogEntry entry;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final running = entry.isRunning;
    final dotColor = entry.disabled
        ? scheme.onSurfaceVariant
        : (running ? Colors.green.shade600 : Colors.red.shade600);

    return ListTile(
      key: ValueKey('mcp-catalog-tile-${entry.name}'),
      onTap: onTap,
      leading: _StatusDot(color: dotColor),
      title: Text(entry.name),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 2),
            child: _StatusChip(label: _statusLabelFor(entry)),
          ),
          if (entry.description.isNotEmpty)
            Text(
              entry.description,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
        ],
      ),
      trailing: const Icon(Icons.chevron_right),
    );
  }
}

/// Curated status pill for a catalog row (T-MP-7). Replaces the raw docker
/// `{{.Status}}` string with one of `Active` / `Inactive` / `Restarting` /
/// `Disabled`. Theme-aware so dark mode stays legible — colours come from
/// `colorScheme`, mirroring `SubmissionStatusBadge`.
class _StatusChip extends StatelessWidget {
  const _StatusChip({required this.label});

  /// One of `active` / `inactive` / `restarting` / `disabled`.
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final (Color bg, Color fg) = switch (label) {
      'active' => (scheme.primaryContainer, scheme.onPrimaryContainer),
      'restarting' => (scheme.tertiaryContainer, scheme.onTertiaryContainer),
      'inactive' => (scheme.errorContainer, scheme.onErrorContainer),
      _ => (scheme.surfaceContainerHighest, scheme.onSurfaceVariant),
    };
    final display = label.isEmpty
        ? label
        : '${label[0].toUpperCase()}${label.substring(1)}';
    return Chip(
      label: Text(display),
      labelStyle: theme.textTheme.labelSmall
          ?.copyWith(color: fg, fontWeight: FontWeight.w600),
      backgroundColor: bg,
      side: BorderSide.none,
      visualDensity: VisualDensity.compact,
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      padding: const EdgeInsets.symmetric(horizontal: 8),
    );
  }
}

class _StatusDot extends StatelessWidget {
  const _StatusDot({required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 12,
      height: 12,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
      ),
    );
  }
}

// ─── Top-level banners ────────────────────────────────────────────

class _CatalogErrorsBanner extends StatelessWidget {
  const _CatalogErrorsBanner({required this.errors});

  final List<String> errors;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.errorContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.warning_amber_outlined, color: scheme.onErrorContainer),
              const SizedBox(width: 8),
              Text(
                'Catalog has validation errors',
                style: Theme.of(context).textTheme.titleSmall?.copyWith(
                      color: scheme.onErrorContainer,
                    ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          ...errors.map(
            (e) => Padding(
              padding: const EdgeInsets.only(left: 28, top: 2),
              child: Text(
                '• $e',
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                      color: scheme.onErrorContainer,
                    ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ErrorBanner extends StatelessWidget {
  const _ErrorBanner({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.errorContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.error_outline, color: scheme.onErrorContainer),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              message,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: scheme.onErrorContainer,
                  ),
            ),
          ),
        ],
      ),
    );
  }
}

// ─── Admin subtitle ───────────────────────────────────────────────

/// One-line caption above the list (T-RC-5): this screen is repurposed as
/// an admin-only operational view, so it names that intent in-screen. The
/// Settings hub already gates the tile behind the admin probe; the caption
/// reinforces it for anyone who reaches the screen via a deep link.
class _AdminSubtitle extends StatelessWidget {
  const _AdminSubtitle();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Text(
        'Operational view of MCPs running on your PocketHands server. '
        'Visible to administrators only.',
        style: theme.textTheme.bodySmall
            ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
      ),
    );
  }
}

// ─── Empty / error / unauthorized states ──────────────────────────

class _EmptyState extends StatelessWidget {
  const _EmptyState();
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
            Icon(Icons.inventory_2_outlined,
                size: 64, color: scheme.onSurfaceVariant),
            const SizedBox(height: 12),
            Text('No server resources', style: text.titleMedium),
            const SizedBox(height: 4),
            Text(
              'Add an `*.yml` entry under `pockethands/mcp-catalog/` '
              'and tap "Reload catalog" to bring it up.',
              style:
                  text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}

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
            Icon(Icons.lock_person_outlined,
                size: 64, color: scheme.onSurfaceVariant),
            const SizedBox(height: 12),
            Text('Sign-in required', style: text.titleMedium),
            const SizedBox(height: 4),
            Text(
              "Your session expired. We'll send you back to sign in.",
              style:
                  text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      ),
    );
  }
}

class _LoadFailed extends StatelessWidget {
  const _LoadFailed({required this.message, required this.onRetry});
  final String message;
  final VoidCallback onRetry;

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
            Text("Couldn't load server resources", style: text.titleMedium),
            const SizedBox(height: 4),
            Text(
              message,
              style:
                  text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 16),
            FilledButton.tonalIcon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh),
              label: const Text('Retry'),
            ),
          ],
        ),
      ),
    );
  }
}
