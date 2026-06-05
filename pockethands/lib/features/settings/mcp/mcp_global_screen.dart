// MCP tab — Global side (M6 tracker line: "MCP tab — Global side") —
// PRD §7.7 "MCP tab":
//
//   - Similar dual-tab. Global = user setting via
//     `agent_settings_diff.mcp_config`. Project = read-only viewer of
//     `.openhands/mcp.json`.
//   - Add/edit server: Name, Command, Args, Env vars, "Test" button
//     (calls the MCP server's `tools/list` and shows the result).
//
// This iteration covers the GLOBAL side only. The PRD project side
// is implicitly the "MCP tab" sibling and a future task; this screen
// mounts standalone at `/settings/mcp` so deep links work and a
// future parent screen can host both tabs.
//
// Deliberate scope cuts (NOT in this task):
//   - "Test" button. The PRD describes it as "calls the MCP server's
//     `tools/list` and shows the result", which requires a server-side
//     endpoint OpenHands does not expose at the `/api/v1/settings`
//     surface — it would need a dedicated probe route. Adding that is
//     a polish concern; the save flow works without it, just like the
//     System-prompt tab shipped without a line-number gutter. Tracked
//     informally as a follow-up task.
//   - Sub-tabs widget (Global | Project). Project side is its own
//     future tracker line — until it lands, the global screen mounts
//     standalone at `/settings/mcp`.
//
// Per-user isolation is handled by the auth interceptor (PRD §3.6):
// every list / save lands against the active account's settings, so
// two signed-in users never overwrite each other's MCP config.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/cache/cache_scope.dart';
import '../../../core/server/server_config.dart';
import '../settings_cache_repository.dart';
import 'mcp_block_dialog.dart';
import 'mcp_classify.dart';
import 'mcp_request_form_screen.dart';
import 'mcp_service.dart';
import 'recommended_flag.dart';

// ─── List state controller ────────────────────────────────────────

@immutable
class McpListState {
  const McpListState({
    this.isLoading = false,
    this.isSaving = false,
    this.servers = const <McpServerConfig>[],
    this.unauthorized = false,
    this.lastError,
  });

  /// True while `GET /api/v1/settings` is in flight.
  final bool isLoading;

  /// True while a `POST /api/v1/settings` save is in flight (drives
  /// the per-row spinner during an edit/delete commit).
  final bool isSaving;

  /// Last-fetched (or last-saved) server list, alphabetical.
  final List<McpServerConfig> servers;

  /// 401/403 observed on the last call.
  final bool unauthorized;

  /// Most recent error message (null after a successful refresh).
  final String? lastError;

  McpListState copyWith({
    bool? isLoading,
    bool? isSaving,
    List<McpServerConfig>? servers,
    bool? unauthorized,
    String? lastError,
    bool clearLastError = false,
  }) {
    return McpListState(
      isLoading: isLoading ?? this.isLoading,
      isSaving: isSaving ?? this.isSaving,
      servers: servers ?? this.servers,
      unauthorized: unauthorized ?? this.unauthorized,
      lastError: clearLastError ? null : (lastError ?? this.lastError),
    );
  }
}

class McpListController extends StateNotifier<McpListState> {
  McpListController({required Ref ref})
      : _ref = ref,
        super(const McpListState());

  final Ref _ref;

  /// (Re)fetch the global MCP server list.
  ///
  /// T-C7b-2c — cache-first (PRD §5 T-C7): paint the last-known MCP list from
  /// [SettingsCacheRepository] instantly (offline + perf win), then revalidate
  /// against the network. A successful GET persists the fresh list for the next
  /// cold/offline launch; an offline/failed GET keeps the cached list and
  /// swallows the error (never wipe a good cache) — the typed error only
  /// surfaces when there was nothing cached to fall back to.
  Future<void> refresh() async {
    state = state.copyWith(isLoading: true, clearLastError: true);

    final cache = _ref.read(settingsCacheRepositoryProvider);
    final scope = _ref.read(cacheScopeProvider);

    // 1. Cache-first paint. `readBlob` never throws (null on cold/unavailable),
    // so it's safe to await on the load path. The MCP list is stored as a JSON
    // list of McpServerConfig blobs (an empty list is a real "no servers"
    // value).
    final cached = _decodeCachedServers(
      await cache.readBlob(scope: scope, key: SettingsCacheKeys.mcpGlobal),
    );
    if (!mounted) return;
    final hadCache = cached != null;
    if (hadCache) {
      state = state.copyWith(
        isLoading: false,
        unauthorized: false,
        servers: cached,
      );
    }

    // 2. Revalidate against the server.
    final service = _ref.read(mcpServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final r = await service.getServers(baseUrl: baseUrl);
    if (!mounted) return;
    switch (r) {
      case GetMcpServersOk(:final servers):
        state = state.copyWith(
          isLoading: false,
          unauthorized: false,
          servers: servers,
        );
        // Persist the fresh list for the next cold/offline launch.
        await cache.writeBlob(
          scope: scope,
          key: SettingsCacheKeys.mcpGlobal,
          value: servers.map((s) => s.toJson()).toList(),
        );
      case GetMcpServersUnauthorized():
        state = state.copyWith(
          isLoading: false,
          unauthorized: true,
          lastError: 'Your session expired. Please sign in again.',
        );
      case GetMcpServersError(:final message):
        // Offline / failed fetch: if we already painted a cached list, keep it
        // and swallow the error; otherwise surface the typed error as before.
        state = hadCache
            ? state.copyWith(isLoading: false)
            : state.copyWith(isLoading: false, lastError: message);
    }
  }

  /// Decode a cached blob (a JSON `List` of McpServerConfig maps) back into
  /// models. Returns `null` for a cold/absent/corrupt cache so the caller can
  /// tell "no cache" apart from "cached an empty list" (a real "no servers"
  /// value).
  static List<McpServerConfig>? _decodeCachedServers(Object? raw) {
    if (raw is! List) return null;
    final out = <McpServerConfig>[];
    for (final item in raw) {
      final s = McpServerConfig.fromJson(item);
      if (s != null) out.add(s);
    }
    return List<McpServerConfig>.unmodifiable(out);
  }

  /// Add or update [server] and persist via `POST /settings`. Match
  /// is by name (the only identity we have); a brand-new server is
  /// just one whose name isn't already in [state.servers].
  Future<SaveMcpServersResult> upsertServer(McpServerConfig server,
      {String? replacingName}) async {
    final next = <McpServerConfig>[];
    final replacementKey = replacingName ?? server.name;
    var inserted = false;
    for (final existing in state.servers) {
      if (existing.name == replacementKey) {
        next.add(server);
        inserted = true;
      } else {
        next.add(existing);
      }
    }
    if (!inserted) next.add(server);
    return _commit(next);
  }

  /// Remove the server with [name] (idempotent) and persist.
  Future<SaveMcpServersResult> deleteServer(String name) async {
    final next = state.servers.where((s) => s.name != name).toList();
    return _commit(next);
  }

  Future<SaveMcpServersResult> _commit(
      List<McpServerConfig> next) async {
    state = state.copyWith(isSaving: true, clearLastError: true);
    // Stable alphabetical order on the wire matches the service's
    // parse-time sort and avoids needless diffs on round-trip.
    next.sort((a, b) =>
        a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    final service = _ref.read(mcpServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final r = await service.saveServers(
      baseUrl: baseUrl,
      servers: next,
    );
    if (!mounted) return r;
    switch (r) {
      case SaveMcpServersOk():
        state = state.copyWith(
          isSaving: false,
          servers: List<McpServerConfig>.unmodifiable(next),
        );
      case SaveMcpServersUnauthorized():
        state = state.copyWith(
          isSaving: false,
          unauthorized: true,
          lastError: 'Your session expired. Please sign in again.',
        );
      case SaveMcpServersError(:final message):
        state = state.copyWith(isSaving: false, lastError: message);
    }
    return r;
  }
}

final mcpListControllerProvider = StateNotifierProvider.autoDispose<
    McpListController, McpListState>((ref) {
  final c = McpListController(ref: ref);
  // ignore: discarded_futures
  c.refresh();
  return c;
});

// ─── Screen ───────────────────────────────────────────────────────

/// "My MCP servers" — the user's per-user MCP server list (PRD §7
/// "My MCP servers" / POCKETHANDS_REMOVE_COMMUNITY_AND_RECOMMENDED §AC-4).
/// Re-labelled from the old "MCP servers" to emphasise that each entry runs
/// in the signed-in user's own isolated container — no other user sees it.
class McpGlobalScreen extends ConsumerWidget {
  /// [recommendedEnabled] defaults to the production [kRecommendedMcpsEnabled]
  /// flag so callers keep constructing `const McpGlobalScreen()`. It exists as
  /// a parameter purely so widget tests can exercise both the flag-on and
  /// flag-off "Browse recommended" visibility paths (AC-7 / AC-10).
  const McpGlobalScreen({super.key, this.recommendedEnabled = kRecommendedMcpsEnabled});

  /// Whether the "Browse recommended" AppBar action is shown. When `false`
  /// the action is omitted entirely (not merely disabled).
  final bool recommendedEnabled;

  /// Route path — registered in `app.dart`. Reserved for a future
  /// parent `McpScreen` that will host both Global and Project tabs.
  static const String routePath = '/settings/mcp';
  static const String routeName = 'mcp-global';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(mcpListControllerProvider);
    final ctrl = ref.read(mcpListControllerProvider.notifier);

    Widget body;
    if (state.isLoading && state.servers.isEmpty) {
      body = ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [
          SizedBox(height: 120),
          Center(child: CircularProgressIndicator()),
          SizedBox(height: 16),
          Center(child: Text('Loading MCP servers…')),
        ],
      );
    } else if (state.unauthorized) {
      body = ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [SizedBox(height: 96), _Unauthorized()],
      );
    } else if (state.lastError != null && state.servers.isEmpty) {
      body = ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          const SizedBox(height: 96),
          _LoadFailed(message: state.lastError!),
        ],
      );
    } else if (state.servers.isEmpty) {
      body = ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          const SizedBox(height: 96),
          _EmptyState(onAdd: () => _openEditor(context, ref)),
        ],
      );
    } else {
      body = ListView.separated(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.symmetric(vertical: 8),
        itemCount: state.servers.length,
        separatorBuilder: (_, _) => const Divider(height: 1),
        itemBuilder: (context, i) {
          final s = state.servers[i];
          return _ServerTile(
            server: s,
            isBusy: state.isSaving,
            onEdit: () => _openEditor(context, ref, existing: s),
            onDelete: () => _confirmDelete(context, ref, s),
          );
        },
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('My MCP servers'),
        actions: [
          // Gated behind kRecommendedMcpsEnabled (AC-7): omitted entirely
          // until the per-user reconciler is live, so users can't reach the
          // Recommended "Install" flow while it would still create shared
          // containers. Visible even when the list is non-empty (AC-5).
          if (recommendedEnabled)
            IconButton(
              key: const ValueKey('mcp-browse-recommended'),
              tooltip: 'Browse recommended',
              onPressed: () => context.push('/settings/mcp/recommended'),
              icon: const Icon(Icons.star_outline),
            ),
          IconButton(
            tooltip: 'Refresh',
            onPressed: state.isLoading ? null : ctrl.refresh,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      floatingActionButton: state.unauthorized
          ? null
          : FloatingActionButton.extended(
              key: const ValueKey('mcp-global-create-fab'),
              onPressed: () => _openEditor(context, ref),
              icon: const Icon(Icons.add),
              label: const Text('Add server'),
            ),
      body: RefreshIndicator(
        onRefresh: ctrl.refresh,
        child: body,
      ),
    );
  }

  Future<void> _openEditor(
    BuildContext context,
    WidgetRef ref, {
    McpServerConfig? existing,
  }) async {
    final result = await Navigator.of(context).push<McpServerConfig>(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => _McpEditorPage(existing: existing),
      ),
    );
    if (result == null) return;
    final ctrl = ref.read(mcpListControllerProvider.notifier);
    final r = await ctrl.upsertServer(
      result,
      replacingName: existing?.name,
    );
    if (!context.mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    switch (r) {
      case SaveMcpServersOk():
        messenger?.showSnackBar(
          SnackBar(content: Text('Saved "${result.name}"')),
        );
      case SaveMcpServersUnauthorized():
        messenger?.showSnackBar(
          const SnackBar(
            content:
                Text('Your session expired. Please sign in again.'),
          ),
        );
      case SaveMcpServersError(:final message):
        messenger?.showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _confirmDelete(
    BuildContext context,
    WidgetRef ref,
    McpServerConfig server,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('Remove MCP server?'),
        content: Text(
          '"${server.name}" will be removed from your global MCP '
          'configuration. The agent will stop loading its tools on '
          'the next conversation.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogCtx).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton.tonal(
            onPressed: () => Navigator.of(dialogCtx).pop(true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    if (!context.mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    final r = await ref
        .read(mcpListControllerProvider.notifier)
        .deleteServer(server.name);
    if (!context.mounted) return;
    switch (r) {
      case SaveMcpServersOk():
        messenger?.showSnackBar(
          SnackBar(content: Text('Removed "${server.name}"')),
        );
      case SaveMcpServersUnauthorized():
        messenger?.showSnackBar(
          const SnackBar(
            content:
                Text('Your session expired. Please sign in again.'),
          ),
        );
      case SaveMcpServersError(:final message):
        messenger?.showSnackBar(SnackBar(content: Text(message)));
    }
  }
}

// ─── Row tile ─────────────────────────────────────────────────────

class _ServerTile extends StatelessWidget {
  const _ServerTile({
    required this.server,
    required this.isBusy,
    required this.onEdit,
    required this.onDelete,
  });

  final McpServerConfig server;
  final bool isBusy;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final argv = [server.command, ...server.args].join(' ');
    final envCount = server.env.length;

    final trailing = isBusy
        ? const SizedBox(
            width: 24,
            height: 24,
            child: CircularProgressIndicator(strokeWidth: 2),
          )
        : PopupMenuButton<String>(
            key: ValueKey('mcp-overflow-${server.name}'),
            onSelected: (v) {
              if (v == 'edit') onEdit();
              if (v == 'delete') onDelete();
            },
            itemBuilder: (_) => const [
              PopupMenuItem<String>(value: 'edit', child: Text('Edit')),
              PopupMenuItem<String>(value: 'delete', child: Text('Remove')),
            ],
          );

    return ListTile(
      key: ValueKey('mcp-tile-${server.name}'),
      onTap: isBusy ? null : onEdit,
      onLongPress: isBusy ? null : onDelete,
      title: Text(server.name),
      subtitle: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            argv,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              fontFamily: 'monospace',
              fontFamilyFallback: const ['Menlo', 'Consolas', 'Courier'],
              color: scheme.onSurfaceVariant,
            ),
          ),
          if (envCount > 0)
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: Text(
                '$envCount env var${envCount == 1 ? '' : 's'}',
                style: theme.textTheme.labelSmall
                    ?.copyWith(color: scheme.onSurfaceVariant),
              ),
            ),
        ],
      ),
      trailing: trailing,
    );
  }
}

// ─── Editor page ──────────────────────────────────────────────────

/// The three add-MCP transports the editor can express (PRD §4.1).
///
/// - [remote] (Mode A): the Claude-style simple case — Name + Server URL +
///   optional API key. The DEFAULT mode, and the only one a typical user
///   needs (PRD §4.1 Mode A). Persisting a remote entry is wired in the next
///   task (T5: `{url, headers}` round-trip via the validated add path), so in
///   this iteration the Remote field set is presented but Save is gated.
/// - [command] (Mode B): the existing stdio Command / Args / Env form, kept
///   under an "Advanced" framing because most users should add remotes. This
///   is the only mode that persists today (unchanged `McpServerConfig` flow).
/// - [pasteJson] (Mode C): a single textarea for the Cursor/Claude
///   `{"mcpServers": …}` (or OpenHands `*_servers`) shape. Parsing + the
///   per-entry portable/blocked preview is wired in a later task (T6/T7); this
///   iteration presents the field set only.
enum _McpEditorMode { remote, command, pasteJson }

/// Remote sub-transport (PRD §4.1 Mode A sub-toggle). Irrelevant to
/// portability; defaults to the modern [shttp].
enum _RemoteTransport { shttp, sse }

class _McpEditorPage extends StatefulWidget {
  const _McpEditorPage({this.existing});
  final McpServerConfig? existing;

  @override
  State<_McpEditorPage> createState() => _McpEditorPageState();
}

class _McpEditorPageState extends State<_McpEditorPage> {
  /// Currently-selected transport. Defaults to [_McpEditorMode.remote] for a
  /// new server (PRD §4.1 — Remote is the default tab); when editing an
  /// existing stdio entry we open straight into [_McpEditorMode.command].
  late _McpEditorMode _mode;

  late final TextEditingController _name;
  // Remote (Mode A) fields.
  late final TextEditingController _url;
  late final TextEditingController _apiKey;
  _RemoteTransport _remoteTransport = _RemoteTransport.shttp;
  // Command (Mode B / stdio) fields.
  late final TextEditingController _command;
  late final TextEditingController _args;
  // Env vars are edited as KEY=VALUE lines, one per line. We chose
  // a textarea over a structured key/value form to keep this iter
  // tractable; the parser tolerates blank lines and trims whitespace.
  late final TextEditingController _env;
  // Paste JSON (Mode C) field.
  late final TextEditingController _paste;
  String? _nameError;

  bool get _isEditing => widget.existing != null;

  @override
  void initState() {
    super.initState();
    final e = widget.existing;
    // Existing entries are stdio (the model carries only command/args/env),
    // so editing always opens the Command mode; new adds default to Remote.
    _mode = e == null ? _McpEditorMode.remote : _McpEditorMode.command;
    _name = TextEditingController(text: e?.name ?? '');
    _url = TextEditingController();
    _apiKey = TextEditingController();
    _command = TextEditingController(text: e?.command ?? '');
    _args = TextEditingController(
      text: e == null ? '' : e.args.join(' '),
    );
    _env = TextEditingController(
      text: e == null
          ? ''
          : e.env.entries
              .map((kv) => '${kv.key}=${kv.value}')
              .join('\n'),
    );
    _paste = TextEditingController();
    _name.addListener(_validate);
    _command.addListener(() => setState(() {}));
    _url.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    _apiKey.dispose();
    _command.dispose();
    _args.dispose();
    _env.dispose();
    _paste.dispose();
    super.dispose();
  }

  void _validate() {
    final v = _name.text.trim();
    final err = v.isEmpty
        ? 'Name is required.'
        : (McpService.isValidName(v)
            ? null
            : 'Use only letters, numbers, underscores, or hyphens.');
    if (err != _nameError) {
      setState(() => _nameError = err);
    }
  }

  /// Save is enabled only for the [_McpEditorMode.command] (stdio) path, which
  /// is the only transport that persists in this iteration. Remote (T5) and
  /// Paste JSON (T6/T7) wire their own commit paths in later tasks, so their
  /// Save stays gated here while their field sets are exercised.
  bool get _canSave =>
      _mode == _McpEditorMode.command &&
      _nameError == null &&
      _name.text.trim().isNotEmpty &&
      _command.text.trim().isNotEmpty;

  /// Split argv on whitespace. We deliberately don't try to honour
  /// shell quoting — the average MCP server is launched with simple
  /// args (`-y @org/pkg`) and the few that need spaces in a single
  /// arg are rare enough to defer until a real user hits the case.
  List<String> _parsedArgs() {
    final raw = _args.text.trim();
    if (raw.isEmpty) return const <String>[];
    return raw
        .split(RegExp(r'\s+'))
        .where((s) => s.isNotEmpty)
        .toList(growable: false);
  }

  /// Parse `KEY=VALUE` lines into a map. Empty / comment lines are
  /// dropped; malformed lines (no `=`) are dropped silently — we
  /// could surface an error but the env field is rarely-used polish.
  Map<String, String> _parsedEnv() {
    final out = <String, String>{};
    for (final line in _env.text.split('\n')) {
      final s = line.trim();
      if (s.isEmpty || s.startsWith('#')) continue;
      final eq = s.indexOf('=');
      if (eq <= 0) continue;
      final k = s.substring(0, eq).trim();
      final v = s.substring(eq + 1);
      if (k.isEmpty) continue;
      out[k] = v;
    }
    return out;
  }

  /// Handle the Command (Mode B / stdio) Save. Runs the §4.2 portability gate
  /// before persisting: a non-portable stdio command (host path, localhost, a
  /// known local-only launcher) is BLOCKED — instead of popping the entry we
  /// show the §4.2 block dialog (PRD §4.1 Mode B). If the user taps "Request
  /// this MCP" we route to the pre-filled request form (T14, PRD §6.1).
  /// Portable entries pop the [McpServerConfig] to the list as before.
  Future<void> _onSavePressed() async {
    final server = McpServerConfig(
      name: _name.text.trim(),
      command: _command.text.trim(),
      args: _parsedArgs(),
      env: _parsedEnv(),
    );
    final entry = <String, Object?>{
      'command': server.command,
      'args': server.args,
      'env': server.env,
    };
    final classification = classifyMcpEntry(entry);
    if (!classification.portable) {
      final prefill = await showMcpNonPortableBlockDialog(
        context,
        name: server.name,
        entry: entry,
        classification: classification,
      );
      if (!mounted) return;
      if (prefill != null) {
        // T14 (PRD §6.1): open the request form pre-filled from the rejected
        // entry, handing the prefill across via the route's `extra`.
        context.push(McpRequestFormScreen.routePath, extra: prefill);
      }
      return;
    }
    Navigator.of(context).pop(server);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: Text(_isEditing ? 'Edit MCP server' : 'Add MCP server'),
        actions: [
          TextButton(
            key: const ValueKey('mcp-editor-save'),
            onPressed: _canSave ? _onSavePressed : null,
            child: const Text('Save'),
          ),
        ],
      ),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(
              'MCP servers extend the agent with extra tools. Global '
              'servers apply to every conversation; per-project '
              'servers live in `.openhands/mcp.json` and are loaded '
              'automatically.',
              style: theme.textTheme.bodyMedium
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 16),
            // Transport picker (PRD §4.1) — switching segments swaps the
            // visible field set below. Disabled while editing because an
            // existing entry's transport is fixed (remove + re-add to change).
            SegmentedButton<_McpEditorMode>(
              key: const ValueKey('mcp-editor-transport'),
              segments: const [
                ButtonSegment<_McpEditorMode>(
                  value: _McpEditorMode.remote,
                  label: Text('Remote'),
                ),
                ButtonSegment<_McpEditorMode>(
                  value: _McpEditorMode.command,
                  label: Text('Command'),
                ),
                ButtonSegment<_McpEditorMode>(
                  value: _McpEditorMode.pasteJson,
                  label: Text('Paste JSON'),
                ),
              ],
              selected: <_McpEditorMode>{_mode},
              showSelectedIcon: false,
              onSelectionChanged: _isEditing
                  ? null
                  : (selection) =>
                      setState(() => _mode = selection.first),
            ),
            const SizedBox(height: 16),
            ..._buildModeFields(theme, scheme),
            const SizedBox(height: 24),
          ],
        ),
      ),
    );
  }

  /// The transport-specific field set for the current [_mode]. Exactly one
  /// mode's fields are mounted at a time, so the per-field [ValueKey]s never
  /// collide across modes.
  List<Widget> _buildModeFields(ThemeData theme, ColorScheme scheme) {
    switch (_mode) {
      case _McpEditorMode.remote:
        return _remoteFields(theme, scheme);
      case _McpEditorMode.command:
        return _commandFields(theme, scheme);
      case _McpEditorMode.pasteJson:
        return _pasteFields(theme, scheme);
    }
  }

  /// Shared Name field used by the Remote and Command modes.
  Widget _nameField() {
    return TextField(
      key: const ValueKey('mcp-editor-name'),
      controller: _name,
      readOnly: _isEditing,
      decoration: InputDecoration(
        labelText: 'Name',
        helperText: _isEditing
            ? 'Name is fixed (remove + re-add to rename).'
            : 'Letters, numbers, _ and - only.',
        errorText: _isEditing ? null : _nameError,
        border: const OutlineInputBorder(),
      ),
    );
  }

  // ── Mode A — Remote (URL) ──────────────────────────────────────
  List<Widget> _remoteFields(ThemeData theme, ColorScheme scheme) {
    const mono = TextStyle(
      fontFamily: 'monospace',
      fontFamilyFallback: <String>['Menlo', 'Consolas', 'Courier'],
    );
    return [
      _nameField(),
      const SizedBox(height: 16),
      TextField(
        key: const ValueKey('mcp-editor-url'),
        controller: _url,
        keyboardType: TextInputType.url,
        decoration: const InputDecoration(
          labelText: 'Server URL',
          hintText: 'https://mcp.example.com/shttp',
          helperText: 'An https URL to a remote MCP server.',
          border: OutlineInputBorder(),
        ),
        style: mono,
      ),
      const SizedBox(height: 16),
      TextField(
        key: const ValueKey('mcp-editor-apikey'),
        controller: _apiKey,
        decoration: const InputDecoration(
          labelText: 'API key (optional)',
          hintText: 'Sent as an Authorization header.',
          border: OutlineInputBorder(),
        ),
        style: mono,
      ),
      const SizedBox(height: 16),
      Align(
        alignment: Alignment.centerLeft,
        child: SegmentedButton<_RemoteTransport>(
          key: const ValueKey('mcp-editor-remote-transport'),
          segments: const [
            ButtonSegment<_RemoteTransport>(
              value: _RemoteTransport.shttp,
              label: Text('SHTTP'),
            ),
            ButtonSegment<_RemoteTransport>(
              value: _RemoteTransport.sse,
              label: Text('SSE'),
            ),
          ],
          selected: <_RemoteTransport>{_remoteTransport},
          showSelectedIcon: false,
          onSelectionChanged: (s) =>
              setState(() => _remoteTransport = s.first),
        ),
      ),
      const SizedBox(height: 12),
      _InfoBanner(
        key: const ValueKey('mcp-editor-remote-pending'),
        scheme: scheme,
        text: 'Saving Remote (URL) servers arrives in the next update. '
            'For now, use Command (stdio) or browse Recommended MCPs.',
      ),
    ];
  }

  // ── Mode B — Command (stdio), advanced ─────────────────────────
  List<Widget> _commandFields(ThemeData theme, ColorScheme scheme) {
    const mono = TextStyle(
      fontFamily: 'monospace',
      fontFamilyFallback: <String>['Menlo', 'Consolas', 'Courier'],
    );
    return [
      Text(
        'Advanced — runs a command inside your isolated container. '
        'Most users should use Remote (URL).',
        style:
            theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
      ),
      const SizedBox(height: 12),
      _nameField(),
      const SizedBox(height: 16),
      TextField(
        key: const ValueKey('mcp-editor-command'),
        controller: _command,
        decoration: const InputDecoration(
          labelText: 'Command',
          hintText: 'e.g. npx',
          border: OutlineInputBorder(),
        ),
        style: mono,
      ),
      const SizedBox(height: 16),
      TextField(
        key: const ValueKey('mcp-editor-args'),
        controller: _args,
        decoration: const InputDecoration(
          labelText: 'Args (whitespace-separated)',
          hintText: '-y @modelcontextprotocol/server-filesystem /tmp',
          border: OutlineInputBorder(),
        ),
        style: mono,
      ),
      const SizedBox(height: 16),
      TextField(
        key: const ValueKey('mcp-editor-env'),
        controller: _env,
        minLines: 3,
        maxLines: 8,
        keyboardType: TextInputType.multiline,
        textInputAction: TextInputAction.newline,
        decoration: const InputDecoration(
          labelText: 'Env vars (one KEY=VALUE per line)',
          hintText: 'GITHUB_TOKEN=ghp_…\nLOG_LEVEL=info',
          border: OutlineInputBorder(),
          alignLabelWithHint: true,
        ),
        style: mono,
      ),
      const SizedBox(height: 8),
      // Stub "Test connection" affordance (T-RC-7 / PRD §7.7). Enabled
      // only when the form is valid (re-uses _canSave's validator); on
      // tap it calls the no-op McpService.testConnection stub and shows a
      // placeholder snackbar. Real probe is a deferred follow-up PRD.
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          key: const ValueKey('mcp-editor-test-connection'),
          onPressed: _canSave ? _testConnection : null,
          icon: const Icon(Icons.network_check),
          label: const Text('Test connection'),
        ),
      ),
    ];
  }

  // ── Mode C — Paste JSON ────────────────────────────────────────
  List<Widget> _pasteFields(ThemeData theme, ColorScheme scheme) {
    return [
      Text(
        'Paste a Cursor/Claude `{"mcpServers": …}` block or an OpenHands '
        '`{"sse_servers": …}` config. Each entry is checked for '
        'portability before import.',
        style:
            theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
      ),
      const SizedBox(height: 12),
      TextField(
        key: const ValueKey('mcp-editor-paste'),
        controller: _paste,
        minLines: 6,
        maxLines: 16,
        keyboardType: TextInputType.multiline,
        textInputAction: TextInputAction.newline,
        decoration: const InputDecoration(
          labelText: 'MCP JSON',
          hintText: '{\n  "mcpServers": {\n    "fetch": { … }\n  }\n}',
          border: OutlineInputBorder(),
          alignLabelWithHint: true,
        ),
        style: const TextStyle(
          fontFamily: 'monospace',
          fontFamilyFallback: <String>['Menlo', 'Consolas', 'Courier'],
        ),
      ),
      const SizedBox(height: 12),
      _InfoBanner(
        key: const ValueKey('mcp-editor-paste-pending'),
        scheme: scheme,
        text: 'Parsing the pasted JSON into an import preview arrives in '
            'the next update.',
      ),
    ];
  }

  /// Validates the form (via [_canSave] gating on the button) and runs the
  /// stub connection probe, then surfaces a placeholder result. The real
  /// implementation lands once the server-side probe endpoint exists.
  Future<void> _testConnection() async {
    final server = McpServerConfig(
      name: _name.text.trim(),
      command: _command.text.trim(),
      args: _parsedArgs(),
      env: _parsedEnv(),
    );
    await McpService.testConnection(server);
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content:
            Text('Test connection coming soon — placeholder result: OK'),
      ),
    );
  }
}

/// Small inset banner used to flag a field set whose persistence lands in a
/// follow-up task (Remote → T5, Paste JSON → T6/T7).
class _InfoBanner extends StatelessWidget {
  const _InfoBanner({super.key, required this.scheme, required this.text});

  final ColorScheme scheme;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.info_outline, size: 18, color: scheme.onSurfaceVariant),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              style: Theme.of(context)
                  .textTheme
                  .bodySmall
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
          ),
        ],
      ),
    );
  }
}

// ─── Empty / error / unauthorized states ──────────────────────────

class _EmptyState extends StatelessWidget {
  const _EmptyState({required this.onAdd});

  /// Opens the add-server editor — wired to the same `_McpEditorPage` flow as
  /// the FAB so the empty state has a first-class primary CTA (AC-4).
  final VoidCallback onAdd;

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
            Icon(Icons.extension_outlined,
                size: 64, color: scheme.onSurfaceVariant),
            const SizedBox(height: 12),
            Text('No MCP servers yet', style: text.titleMedium),
            const SizedBox(height: 4),
            Text(
              'Add a Model Context Protocol server to extend your '
              "agent's capabilities. Each MCP runs in your isolated "
              'container — no other user can see it.',
              style:
                  text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 20),
            FilledButton.icon(
              key: const ValueKey('mcp-empty-add'),
              onPressed: onAdd,
              icon: const Icon(Icons.add),
              label: const Text('Add MCP server'),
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
            Text("Couldn't load MCP servers", style: text.titleMedium),
            const SizedBox(height: 4),
            Text(
              message,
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
