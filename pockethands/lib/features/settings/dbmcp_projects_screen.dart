// Settings → DBMCP "Your databases" sub-screen — T-AP2-FL2, PRD §6.4.
//
// DBMCP is the only category-B catalog MCP. Per PRD §6.4, toggling
// Master DBMCP ON (the T-AP2-FL1 Global MCPs screen) does NOT spin a
// container — it unlocks THIS sub-screen, where the user connects
// individual databases. Each connected database is its own per-user-
// per-project container (PRD §4.4); the user can connect several.
//
// Two widgets live here:
//   - [DbmcpProjectsScreen] — the list view (PRD §6.4 mockup): a row
//     per connected database plus a "+ Add database" button. Removing
//     a project is immediate, no archive (PRD §4.4 — credentials
//     shouldn't linger; the §6.5 confirm-dialog wording is T-AP2-FL4).
//   - [DbmcpAddProjectScreen] — the multi-step add form (PRD §6.4):
//     friendly name, host, database, auth type, username, password.
//     "Save & connect" submits to T-AP2-API3, which test-connects the
//     credentials from a transient container BEFORE persisting them —
//     so a bad password surfaces here as an inline error.
//
// Deliberate scope cuts (owned by sibling tracker tasks, NOT here):
//   - The §6.5 opt-out confirmation dialog wording — T-AP2-FL4.
//   - Per-project status colours (green/orange/red/grey) — T-AP2-FL5.
// The PRD §6.4 mockup's standalone "Test connection" button folds into
// "Save & connect": API3 has no separate test-connect route — its add
// handler runs the transient-container probe itself and refuses to
// persist on failure, so a single submit gives the same guarantee.
//
// Per-user isolation is handled by the auth interceptor (PRD §3.6):
// every read / mutation lands against the active account's settings.

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/server/server_config.dart';
import 'dbmcp_projects_service.dart';

// ─── List-screen state controller ────────────────────────────────────

@immutable
class DbmcpProjectsState {
  const DbmcpProjectsState({
    this.isLoading = false,
    this.projects = const <DbmcpProject>[],
    this.removing = const <String>{},
    this.unauthorized = false,
    this.loadError,
  });

  /// True while the initial `GET /api/v1/settings` is in flight.
  final bool isLoading;

  /// Connected DBMCP projects, in settings-file order.
  final List<DbmcpProject> projects;

  /// `safeId`s whose remove request is in flight (drives the per-row
  /// spinner + disables that row's delete button).
  final Set<String> removing;

  /// 401/403 observed on the last call.
  final bool unauthorized;

  /// Error from the initial project-list load (null on success).
  final String? loadError;

  DbmcpProjectsState copyWith({
    bool? isLoading,
    List<DbmcpProject>? projects,
    Set<String>? removing,
    bool? unauthorized,
    String? loadError,
    bool clearLoadError = false,
  }) {
    return DbmcpProjectsState(
      isLoading: isLoading ?? this.isLoading,
      projects: projects ?? this.projects,
      removing: removing ?? this.removing,
      unauthorized: unauthorized ?? this.unauthorized,
      loadError: clearLoadError ? null : (loadError ?? this.loadError),
    );
  }
}

class DbmcpProjectsController extends StateNotifier<DbmcpProjectsState> {
  DbmcpProjectsController({required Ref ref})
      : _ref = ref,
        super(const DbmcpProjectsState());

  final Ref _ref;

  Future<void> refresh() async {
    state = state.copyWith(
      isLoading: true,
      unauthorized: false,
      clearLoadError: true,
    );
    final service = _ref.read(dbmcpProjectsServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final r = await service.getProjects(baseUrl: baseUrl);
    if (!mounted) return;
    switch (r) {
      case GetDbmcpProjectsOk(:final projects):
        state = state.copyWith(
          isLoading: false,
          unauthorized: false,
          projects: projects,
        );
      case GetDbmcpProjectsUnauthorized():
        state = state.copyWith(isLoading: false, unauthorized: true);
      case GetDbmcpProjectsError(:final message):
        state = state.copyWith(isLoading: false, loadError: message);
    }
  }

  /// Remove project [safeId]. On success the row is dropped from the
  /// local list directly (the route is the authority on the new
  /// state); the result is returned so the caller can show a snackbar.
  Future<DbmcpProjectMutationResult> remove(String safeId) async {
    if (state.removing.contains(safeId)) {
      return const DbmcpProjectMutationError(
          'A change is already in progress.');
    }
    state = state.copyWith(removing: <String>{...state.removing, safeId});
    final service = _ref.read(dbmcpProjectsServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final r = await service.removeProject(baseUrl: baseUrl, name: safeId);
    if (!mounted) return r;
    final nextRemoving = <String>{...state.removing}..remove(safeId);
    switch (r) {
      case DbmcpProjectMutationOk():
        state = state.copyWith(
          removing: nextRemoving,
          projects: state.projects
              .where((p) => p.safeId != safeId)
              .toList(growable: false),
        );
      case DbmcpProjectMutationUnauthorized():
        state = state.copyWith(removing: nextRemoving, unauthorized: true);
      case DbmcpProjectMutationError():
        state = state.copyWith(removing: nextRemoving);
    }
    return r;
  }
}

final dbmcpProjectsControllerProvider = StateNotifierProvider.autoDispose<
    DbmcpProjectsController, DbmcpProjectsState>((ref) {
  final c = DbmcpProjectsController(ref: ref);
  // ignore: discarded_futures
  c.refresh();
  return c;
});

// ─── List screen ─────────────────────────────────────────────────────

class DbmcpProjectsScreen extends ConsumerWidget {
  const DbmcpProjectsScreen({super.key});

  /// Route path — the DBMCP row on the Global MCPs screen links here.
  static const String routePath = '/settings/dbmcp-projects';
  static const String routeName = 'dbmcp-projects';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(dbmcpProjectsControllerProvider);
    final ctrl = ref.read(dbmcpProjectsControllerProvider.notifier);

    Widget body;
    if (state.isLoading) {
      body = ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [
          SizedBox(height: 120),
          Center(child: CircularProgressIndicator()),
          SizedBox(height: 16),
          Center(child: Text('Loading your databases…')),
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
          if (state.projects.isEmpty)
            const _EmptyState()
          else
            for (final p in state.projects)
              _DbmcpProjectTile(
                project: p,
                isRemoving: state.removing.contains(p.safeId),
                onRemove: () => _onRemove(context, ref, p),
              ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
            child: FilledButton.tonalIcon(
              key: const ValueKey('dbmcp-add-database-button'),
              onPressed: () => _onAdd(context, ref),
              icon: const Icon(Icons.add),
              label: const Text('Add database'),
            ),
          ),
        ],
      );
    }

    return Scaffold(
      appBar: AppBar(
        title: const Text('DBMCP — Your databases'),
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
        child: body,
      ),
    );
  }

  Future<void> _onAdd(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    // The add form is pushed as a plain MaterialPageRoute (not a named
    // GoRoute) so it needs no router registration; it pops `true` on a
    // successful save.
    final saved = await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (_) => const DbmcpAddProjectScreen(),
      ),
    );
    if (saved == true) {
      await ref.read(dbmcpProjectsControllerProvider.notifier).refresh();
      messenger?.showSnackBar(
        const SnackBar(content: Text('Database connected')),
      );
    }
  }

  Future<void> _onRemove(
    BuildContext context,
    WidgetRef ref,
    DbmcpProject project,
  ) async {
    // T-AP2-FL4 will interpose the §6.5 confirm dialog here. For FL2 the
    // removal fires immediately (DBMCP cleanup is itself immediate — no
    // 7-day archive, PRD §4.4).
    final messenger = ScaffoldMessenger.maybeOf(context);
    final r = await ref
        .read(dbmcpProjectsControllerProvider.notifier)
        .remove(project.safeId);
    if (!context.mounted) return;
    switch (r) {
      case DbmcpProjectMutationOk():
        messenger?.showSnackBar(
          SnackBar(content: Text('${project.friendlyName} removed')),
        );
      case DbmcpProjectMutationUnauthorized():
        messenger?.showSnackBar(
          const SnackBar(
            content: Text('Your session expired. Please sign in again.'),
          ),
        );
      case DbmcpProjectMutationError(:final message):
        messenger?.showSnackBar(SnackBar(content: Text(message)));
    }
  }
}

// ─── List-screen pieces ──────────────────────────────────────────────

class _Intro extends StatelessWidget {
  const _Intro();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      child: Text(
        'Connect a SQL Server database for your AI agent to query. '
        'Each database runs in its own private container — credentials '
        'are never shared with other users.',
        style: theme.textTheme.bodyMedium
            ?.copyWith(color: theme.colorScheme.onSurfaceVariant),
      ),
    );
  }
}

class _EmptyState extends StatelessWidget {
  const _EmptyState();

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final text = Theme.of(context).textTheme;
    return Padding(
      key: const ValueKey('dbmcp-empty-state'),
      padding: const EdgeInsets.fromLTRB(24, 32, 24, 8),
      child: Column(
        children: [
          Icon(Icons.storage_outlined,
              size: 56, color: scheme.onSurfaceVariant),
          const SizedBox(height: 12),
          Text('No databases connected yet.', style: text.titleMedium),
          const SizedBox(height: 4),
          Text(
            'Tap "Add database" to connect your first one.',
            style: text.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
            textAlign: TextAlign.center,
          ),
        ],
      ),
    );
  }
}

class _DbmcpProjectTile extends StatelessWidget {
  const _DbmcpProjectTile({
    required this.project,
    required this.isRemoving,
    required this.onRemove,
  });

  final DbmcpProject project;
  final bool isRemoving;
  final VoidCallback onRemove;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;

    final Widget trailing = isRemoving
        ? const SizedBox(
            width: 40,
            height: 40,
            child: Center(
              child: SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
            ),
          )
        : IconButton(
            key: ValueKey('dbmcp-remove-${project.safeId}'),
            tooltip: 'Remove',
            icon: const Icon(Icons.delete_outline),
            onPressed: onRemove,
          );

    final subtitle = StringBuffer()
      ..write(project.database.isEmpty ? '—' : project.database)
      ..write(' · ')
      ..write(project.host.isEmpty ? '—' : project.host);

    return Card(
      key: ValueKey('dbmcp-project-tile-${project.safeId}'),
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: ListTile(
        leading: Icon(Icons.storage_outlined, color: scheme.primary),
        title: Text(project.friendlyName, style: theme.textTheme.titleMedium),
        subtitle: Text(subtitle.toString()),
        trailing: trailing,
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
            Text("Couldn't load your databases", style: text.titleMedium),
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

// ─── Add-project form screen ─────────────────────────────────────────

/// Auth-type options for the §6.4 form. Values are exactly the strings
/// T-AP2-API3's `DbmcpProjectRequest.auth_type` Literal accepts.
enum DbmcpAuthType {
  sql('sql', 'SQL Server authentication'),
  windows('windows', 'Windows authentication (NTLM)');

  const DbmcpAuthType(this.wireValue, this.label);

  /// String sent in the request body.
  final String wireValue;

  /// User-facing dropdown label.
  final String label;
}

class DbmcpAddProjectScreen extends ConsumerStatefulWidget {
  const DbmcpAddProjectScreen({super.key});

  @override
  ConsumerState<DbmcpAddProjectScreen> createState() =>
      _DbmcpAddProjectScreenState();
}

class _DbmcpAddProjectScreenState
    extends ConsumerState<DbmcpAddProjectScreen> {
  final _formKey = GlobalKey<FormState>();
  final _nameCtrl = TextEditingController();
  final _hostCtrl = TextEditingController();
  final _databaseCtrl = TextEditingController();
  final _usernameCtrl = TextEditingController();
  final _passwordCtrl = TextEditingController();

  DbmcpAuthType _authType = DbmcpAuthType.sql;
  bool _obscurePassword = true;
  bool _submitting = false;

  /// Server-side failure surfaced inline under the form — most
  /// importantly the `database connection test failed: …` 400 the add
  /// route returns when the supplied credentials are bad (PRD §6.4).
  String? _submitError;

  @override
  void dispose() {
    _nameCtrl.dispose();
    _hostCtrl.dispose();
    _databaseCtrl.dispose();
    _usernameCtrl.dispose();
    _passwordCtrl.dispose();
    super.dispose();
  }

  String? _required(String? value, String label) {
    if (value == null || value.trim().isEmpty) {
      return '$label is required';
    }
    return null;
  }

  /// The friendly name must contain at least one character the server
  /// keeps when it derives the path-safe project id (`[A-Za-z0-9-]`,
  /// truncated to 32) — a name of only spaces / symbols would derive to
  /// an empty id and be rejected with a 400. Catch it here so the user
  /// gets a field-level message instead of a round-trip error.
  String? _validateName(String? value) {
    final required = _required(value, 'Friendly name');
    if (required != null) return required;
    final hasSafeChar = RegExp(r'[A-Za-z0-9]').hasMatch(value!);
    if (!hasSafeChar) {
      return 'Use at least one letter or number';
    }
    return null;
  }

  Future<void> _submit() async {
    setState(() => _submitError = null);
    final form = _formKey.currentState;
    if (form == null || !form.validate()) return;

    setState(() => _submitting = true);
    final service = ref.read(dbmcpProjectsServiceProvider);
    final baseUrl = ref.read(serverConfigProvider).baseUrl;
    final r = await service.addProject(
      baseUrl: baseUrl,
      name: _nameCtrl.text.trim(),
      host: _hostCtrl.text.trim(),
      database: _databaseCtrl.text.trim(),
      username: _usernameCtrl.text,
      password: _passwordCtrl.text,
      authType: _authType.wireValue,
    );
    if (!mounted) return;
    switch (r) {
      case DbmcpProjectMutationOk():
        Navigator.of(context).pop(true);
      case DbmcpProjectMutationUnauthorized():
        setState(() {
          _submitting = false;
          _submitError =
              'Your session expired. Please sign in again.';
        });
      case DbmcpProjectMutationError(:final message):
        setState(() {
          _submitting = false;
          _submitError = message;
        });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: const Text('Add database')),
      body: AbsorbPointer(
        absorbing: _submitting,
        child: Form(
          key: _formKey,
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
            children: [
              Text(
                'Your AI agent will connect to this database in a '
                'private container. Credentials are tested before they '
                'are saved.',
                style: theme.textTheme.bodyMedium?.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 16),
              TextFormField(
                key: const ValueKey('dbmcp-field-name'),
                controller: _nameCtrl,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(
                  labelText: 'Friendly name',
                  helperText: 'Becomes part of the project id',
                  border: OutlineInputBorder(),
                ),
                validator: _validateName,
              ),
              const SizedBox(height: 12),
              TextFormField(
                key: const ValueKey('dbmcp-field-host'),
                controller: _hostCtrl,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(
                  labelText: 'Server name / host',
                  border: OutlineInputBorder(),
                ),
                validator: (v) => _required(v, 'Server name / host'),
              ),
              const SizedBox(height: 12),
              TextFormField(
                key: const ValueKey('dbmcp-field-database'),
                controller: _databaseCtrl,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(
                  labelText: 'Database name',
                  border: OutlineInputBorder(),
                ),
                validator: (v) => _required(v, 'Database name'),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<DbmcpAuthType>(
                key: const ValueKey('dbmcp-field-auth-type'),
                initialValue: _authType,
                decoration: const InputDecoration(
                  labelText: 'Auth type',
                  border: OutlineInputBorder(),
                ),
                items: [
                  for (final t in DbmcpAuthType.values)
                    DropdownMenuItem<DbmcpAuthType>(
                      value: t,
                      child: Text(t.label),
                    ),
                ],
                onChanged: (t) {
                  if (t != null) setState(() => _authType = t);
                },
              ),
              const SizedBox(height: 12),
              TextFormField(
                key: const ValueKey('dbmcp-field-username'),
                controller: _usernameCtrl,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(
                  labelText: 'Username',
                  border: OutlineInputBorder(),
                ),
                validator: (v) => _required(v, 'Username'),
              ),
              const SizedBox(height: 12),
              TextFormField(
                key: const ValueKey('dbmcp-field-password'),
                controller: _passwordCtrl,
                obscureText: _obscurePassword,
                decoration: InputDecoration(
                  labelText: 'Password',
                  border: const OutlineInputBorder(),
                  suffixIcon: IconButton(
                    tooltip: _obscurePassword ? 'Show' : 'Hide',
                    icon: Icon(_obscurePassword
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined),
                    onPressed: () => setState(
                        () => _obscurePassword = !_obscurePassword),
                  ),
                ),
                validator: (v) => _required(v, 'Password'),
              ),
              if (_submitError != null) ...[
                const SizedBox(height: 16),
                _SubmitError(message: _submitError!),
              ],
              const SizedBox(height: 24),
              FilledButton.icon(
                key: const ValueKey('dbmcp-save-connect-button'),
                onPressed: _submitting ? null : _submit,
                icon: _submitting
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child:
                            CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.link),
                label: Text(
                    _submitting ? 'Connecting…' : 'Save & connect'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SubmitError extends StatelessWidget {
  const _SubmitError({required this.message});
  final String message;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      key: const ValueKey('dbmcp-submit-error'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: scheme.errorContainer,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.error_outline, color: scheme.onErrorContainer),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              message,
              style: TextStyle(color: scheme.onErrorContainer),
            ),
          ),
        ],
      ),
    );
  }
}
