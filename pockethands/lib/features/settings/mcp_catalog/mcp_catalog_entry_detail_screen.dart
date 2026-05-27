// MCP catalog — per-entry detail screen — PocketHands Phase G,
// T-AP-G5 (third of three files).
//
// Pushed from `McpCatalogScreen` when the user taps a list row. Shows:
//   - Header: name, description, port, raw status string
//   - "Last build" card from `GET /{name}/build-status` (the hash + the
//     filename of the last build log on disk).
//   - "Build log (tail)" card — only rendered for built-locally entries
//     where the server actually has a log to show.
//   - "Runtime log (tail 200)" card — `docker logs --tail 200` for the
//     `oh-mcp-<name>` container.
//   - "Validation errors" card — populated only when the list endpoint
//     attached per-entry errors[] to this row.
//
// Two GETs run in parallel (`logs?tail=200` + `build-status`); the
// screen survives partial failure of either by rendering an inline
// error inside the affected card instead of a blank screen.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/server/server_config.dart';
import 'mcp_catalog_service.dart';

@immutable
class _DetailState {
  const _DetailState({
    this.isLoading = false,
    this.unauthorized = false,
    this.logs,
    this.buildStatus,
    this.logsError,
    this.buildStatusError,
  });

  final bool isLoading;
  final bool unauthorized;
  final McpCatalogLogs? logs;
  final McpCatalogBuildStatus? buildStatus;
  final String? logsError;
  final String? buildStatusError;

  _DetailState copyWith({
    bool? isLoading,
    bool? unauthorized,
    McpCatalogLogs? logs,
    McpCatalogBuildStatus? buildStatus,
    String? logsError,
    String? buildStatusError,
    bool clearLogsError = false,
    bool clearBuildStatusError = false,
  }) {
    return _DetailState(
      isLoading: isLoading ?? this.isLoading,
      unauthorized: unauthorized ?? this.unauthorized,
      logs: logs ?? this.logs,
      buildStatus: buildStatus ?? this.buildStatus,
      logsError:
          clearLogsError ? null : (logsError ?? this.logsError),
      buildStatusError: clearBuildStatusError
          ? null
          : (buildStatusError ?? this.buildStatusError),
    );
  }
}

class _DetailController extends StateNotifier<_DetailState> {
  _DetailController({required Ref ref, required String entryName})
      : _ref = ref,
        _entryName = entryName,
        super(const _DetailState());

  final Ref _ref;
  final String _entryName;

  Future<void> refresh() async {
    state = state.copyWith(
      isLoading: true,
      clearLogsError: true,
      clearBuildStatusError: true,
    );
    final service = _ref.read(mcpCatalogServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final results = await Future.wait([
      service.getLogs(baseUrl: baseUrl, name: _entryName),
      service.getBuildStatus(baseUrl: baseUrl, name: _entryName),
    ]);
    if (!mounted) return;
    final logsResult = results[0] as GetLogsResult;
    final buildResult = results[1] as GetBuildStatusResult;

    var unauthorized = false;
    String? logsError;
    String? buildStatusError;
    McpCatalogLogs? logsValue;
    McpCatalogBuildStatus? buildStatusValue;

    switch (logsResult) {
      case GetLogsOk():
        logsValue = logsResult.logs;
      case GetLogsUnauthorized():
        unauthorized = true;
        logsError = 'Your session expired. Please sign in again.';
      case GetLogsError(:final message):
        logsError = message;
    }

    switch (buildResult) {
      case GetBuildStatusOk():
        buildStatusValue = buildResult.status;
      case GetBuildStatusUnauthorized():
        unauthorized = true;
        buildStatusError = 'Your session expired. Please sign in again.';
      case GetBuildStatusError(:final message):
        buildStatusError = message;
    }

    state = state.copyWith(
      isLoading: false,
      unauthorized: unauthorized,
      logs: logsValue,
      buildStatus: buildStatusValue,
      logsError: logsError,
      buildStatusError: buildStatusError,
      clearLogsError: logsError == null,
      clearBuildStatusError: buildStatusError == null,
    );
  }
}

final _detailControllerProvider = StateNotifierProvider.autoDispose
    .family<_DetailController, _DetailState, String>((ref, name) {
  final c = _DetailController(ref: ref, entryName: name);
  // ignore: discarded_futures
  c.refresh();
  return c;
});

class McpCatalogEntryDetailScreen extends ConsumerWidget {
  const McpCatalogEntryDetailScreen({super.key, required this.entry});

  final McpCatalogEntry entry;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(_detailControllerProvider(entry.name));
    final ctrl = ref.read(_detailControllerProvider(entry.name).notifier);

    return Scaffold(
      appBar: AppBar(
        title: Text(entry.name),
        actions: [
          IconButton(
            tooltip: 'Refresh',
            onPressed: state.isLoading ? null : ctrl.refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: ctrl.refresh,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.all(16),
          children: [
            _HeaderCard(entry: entry),
            const SizedBox(height: 16),
            if (entry.errors.isNotEmpty) ...[
              _ValidationErrorsCard(errors: entry.errors),
              const SizedBox(height: 16),
            ],
            _BuildStatusCard(
              isLoading: state.isLoading && state.buildStatus == null,
              status: state.buildStatus,
              error: state.buildStatusError,
            ),
            const SizedBox(height: 16),
            _LogCard(
              title: 'Build log (tail)',
              emptyHint:
                  'No build log yet — this entry uses a pre-built image '
                  'or has never been reconciled.',
              isLoading: state.isLoading && state.logs == null,
              body: state.logs?.buildLog ?? '',
              error: state.logsError,
            ),
            const SizedBox(height: 16),
            _LogCard(
              title: 'Runtime log (tail 200)',
              emptyHint:
                  'Container is not running or has produced no output yet.',
              isLoading: state.isLoading && state.logs == null,
              body: state.logs?.runtimeLog ?? '',
              error: state.logsError,
              runtimeReturncode: state.logs?.runtimeReturncode,
            ),
          ],
        ),
      ),
    );
  }
}

class _HeaderCard extends StatelessWidget {
  const _HeaderCard({required this.entry});

  final McpCatalogEntry entry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final running = entry.isRunning;
    final dotColor = entry.disabled
        ? scheme.onSurfaceVariant
        : (running ? Colors.green.shade600 : Colors.red.shade600);

    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 12,
                height: 12,
                decoration: BoxDecoration(
                  color: dotColor,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  entry.disabled ? 'disabled' : entry.status,
                  style: theme.textTheme.bodyMedium,
                ),
              ),
            ],
          ),
          if (entry.description.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(entry.description, style: theme.textTheme.bodyMedium),
          ],
          const SizedBox(height: 8),
          _kv(theme, 'image', entry.image.isEmpty ? '—' : entry.image),
          _kv(theme, 'port', '${entry.port}'),
          if (entry.lastHealth != null)
            _kv(theme, 'last health-check', entry.lastHealth!),
        ],
      ),
    );
  }

  Widget _kv(ThemeData theme, String k, String v) {
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      // SelectableText so admins can copy the image ref / port to share in a
      // bug report (§3.UX item 12 — long diagnostic strings are copyable).
      child: SelectableText.rich(
        TextSpan(
          style: theme.textTheme.bodySmall,
          children: [
            TextSpan(
              text: '$k: ',
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
            TextSpan(
              text: v,
              style: const TextStyle(
                fontFamily: 'monospace',
                fontFamilyFallback: <String>[
                  'Menlo',
                  'Consolas',
                  'Courier',
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BuildStatusCard extends StatelessWidget {
  const _BuildStatusCard({
    required this.isLoading,
    required this.status,
    required this.error,
  });

  final bool isLoading;
  final McpCatalogBuildStatus? status;
  final String? error;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return _Section(
      title: 'Last build',
      child: Builder(
        builder: (context) {
          if (isLoading) {
            return const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: LinearProgressIndicator(),
            );
          }
          if (error != null) {
            return Text(
              error!,
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: scheme.error),
            );
          }
          if (status == null || !status!.builtAtLeastOnce) {
            return Text(
              'No build recorded yet. Tap "Reload catalog" on the '
              'list screen to trigger a build for built-locally '
              'entries.',
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (status!.lastBuildHash != null)
                _mono(
                  context,
                  'hash',
                  status!.lastBuildHash!.length > 16
                      ? '${status!.lastBuildHash!.substring(0, 16)}…'
                      : status!.lastBuildHash!,
                ),
              if (status!.lastBuildLog != null)
                _mono(context, 'log file', status!.lastBuildLog!),
            ],
          );
        },
      ),
    );
  }

  Widget _mono(BuildContext context, String k, String v) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(top: 2),
      // SelectableText so the build hash / log-file path can be copied
      // (§3.UX item 12 — long diagnostic strings are copyable).
      child: SelectableText.rich(
        TextSpan(
          style: theme.textTheme.bodySmall,
          children: [
            TextSpan(
              text: '$k: ',
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
            TextSpan(
              text: v,
              style: const TextStyle(
                fontFamily: 'monospace',
                fontFamilyFallback: <String>[
                  'Menlo',
                  'Consolas',
                  'Courier',
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LogCard extends StatelessWidget {
  const _LogCard({
    required this.title,
    required this.emptyHint,
    required this.isLoading,
    required this.body,
    required this.error,
    this.runtimeReturncode,
  });

  final String title;
  final String emptyHint;
  final bool isLoading;
  final String body;
  final String? error;
  final int? runtimeReturncode;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    final titleWithCode = runtimeReturncode == null
        ? title
        : '$title  (exit ${runtimeReturncode!})';

    return _Section(
      title: titleWithCode,
      child: Builder(
        builder: (context) {
          if (isLoading) {
            return const Padding(
              padding: EdgeInsets.symmetric(vertical: 8),
              child: LinearProgressIndicator(),
            );
          }
          if (error != null) {
            return Text(
              error!,
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: scheme.error),
            );
          }
          if (body.trim().isEmpty) {
            return Text(
              emptyHint,
              style: theme.textTheme.bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
            );
          }
          return Container(
            constraints: const BoxConstraints(maxHeight: 320),
            decoration: BoxDecoration(
              color: scheme.surface,
              border: Border.all(color: scheme.outlineVariant),
              borderRadius: BorderRadius.circular(6),
            ),
            padding: const EdgeInsets.all(8),
            child: Scrollbar(
              child: SingleChildScrollView(
                child: SelectableText(
                  body,
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontFamilyFallback: <String>[
                      'Menlo',
                      'Consolas',
                      'Courier',
                    ],
                    fontSize: 12,
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _ValidationErrorsCard extends StatelessWidget {
  const _ValidationErrorsCard({required this.errors});

  final List<String> errors;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: scheme.errorContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(Icons.warning_amber_outlined,
                  color: scheme.onErrorContainer),
              const SizedBox(width: 8),
              Text(
                'Validation errors',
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

class _Section extends StatelessWidget {
  const _Section({required this.title, required this.child});

  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: theme.textTheme.titleSmall),
          const SizedBox(height: 6),
          child,
        ],
      ),
    );
  }
}
