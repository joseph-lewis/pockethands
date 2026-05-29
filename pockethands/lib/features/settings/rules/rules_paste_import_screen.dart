// Phone-side "Paste a rule" import screen — PRD §7.2 (tracker T8).
//
// The rules half of §7.2: "user pastes markdown ... each becomes a user
// microagent via the existing `PUT /api/v1/user-skills/{name}`." The MCP half
// (Paste MCP JSON) is the sibling `mcp_paste_import_screen.dart` (T7).
//
// The user gives the rule a name and pastes its markdown body, then taps
// Import. Behind the scenes the import goes through [RulesPasteImportService],
// which lists the caller's existing microagents and SKIPS any rule whose name
// already exists — so an import can never overwrite a hand-written rule
// (dedup-never-overwrite, §7.1/§7.3). The result is summarised in a snackbar;
// the richer `ImportResult` counts UI is a separate follow-up (§7.4 / T9).
//
// Per-user isolation: the service rides the active account's JWT, so the import
// only ever touches the caller's own microagents (AGENTS.md rule #3 / §8).

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/server/server_config.dart';
import 'rules_paste_import_service.dart';
import 'user_skills_service.dart';

// ─── Controller ───────────────────────────────────────────────────

@immutable
class RulesPasteImportState {
  const RulesPasteImportState({
    this.isImporting = false,
    this.unauthorized = false,
  });

  /// True while an import is in flight (drives the spinner + disables Import).
  final bool isImporting;

  /// 401/403 observed on the last import.
  final bool unauthorized;

  RulesPasteImportState copyWith({
    bool? isImporting,
    bool? unauthorized,
  }) {
    return RulesPasteImportState(
      isImporting: isImporting ?? this.isImporting,
      unauthorized: unauthorized ?? this.unauthorized,
    );
  }
}

class RulesPasteImportController extends StateNotifier<RulesPasteImportState> {
  RulesPasteImportController({required Ref ref})
      : _ref = ref,
        super(const RulesPasteImportState());

  final Ref _ref;

  /// Import a single pasted rule, deduping by filename (never overwrite).
  Future<ImportRulesResult> importRule({
    required String name,
    required String content,
  }) async {
    state = state.copyWith(isImporting: true, unauthorized: false);
    final service = _ref.read(rulesPasteImportServiceProvider);
    final baseUrl = _ref.read(serverConfigProvider).baseUrl;
    final r = await service.importRules(
      baseUrl: baseUrl,
      rules: [(name: name, content: content)],
    );
    if (!mounted) return r;
    state = state.copyWith(
      isImporting: false,
      unauthorized: r is ImportRulesUnauthorized,
    );
    return r;
  }
}

final rulesPasteImportControllerProvider = StateNotifierProvider.autoDispose<
    RulesPasteImportController, RulesPasteImportState>((ref) {
  return RulesPasteImportController(ref: ref);
});

// ─── Screen ───────────────────────────────────────────────────────

/// "Import a rule" — phone-side paste flow (PRD §7.2 / tracker T8).
class RulesPasteImportScreen extends ConsumerStatefulWidget {
  const RulesPasteImportScreen({super.key});

  /// Route path — registered in `app.dart`. A first-class Settings tile is a
  /// separate follow-up, matching how the sibling MCP paste-import screen and
  /// `agent_config_sync` were each mounted standalone.
  static const String routePath = '/settings/rules/import';
  static const String routeName = 'rules-paste-import';

  @override
  ConsumerState<RulesPasteImportScreen> createState() =>
      _RulesPasteImportScreenState();
}

class _RulesPasteImportScreenState
    extends ConsumerState<RulesPasteImportScreen> {
  late final TextEditingController _name;
  late final TextEditingController _content;
  String? _nameError;

  @override
  void initState() {
    super.initState();
    _name = TextEditingController();
    _content = TextEditingController();
  }

  @override
  void dispose() {
    _name.dispose();
    _content.dispose();
    super.dispose();
  }

  bool get _canImport =>
      _name.text.trim().isNotEmpty && _content.text.trim().isNotEmpty;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final state = ref.watch(rulesPasteImportControllerProvider);
    final ctrl = ref.read(rulesPasteImportControllerProvider.notifier);

    return Scaffold(
      appBar: AppBar(title: const Text('Import a rule')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            Text(
              'Paste a rule (microagent) from your Claude / Cursor setup. Give '
              "it a name and paste its markdown — we'll add it to your rules. A "
              'rule whose name already exists is left untouched (never '
              'overwritten).',
              style: theme.textTheme.bodyMedium
                  ?.copyWith(color: scheme.onSurfaceVariant),
            ),
            const SizedBox(height: 16),
            TextField(
              key: const ValueKey('rules-paste-import-name'),
              controller: _name,
              decoration: InputDecoration(
                labelText: 'Rule name',
                hintText: 'my-imported-rule',
                border: const OutlineInputBorder(),
                errorText: _nameError,
              ),
              onChanged: (_) => setState(() => _nameError = null),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('rules-paste-import-content'),
              controller: _content,
              minLines: 6,
              maxLines: 16,
              keyboardType: TextInputType.multiline,
              textInputAction: TextInputAction.newline,
              decoration: const InputDecoration(
                labelText: 'Rule markdown',
                hintText: '---\ntriggers: []\n---\n\nHow the agent should …',
                border: OutlineInputBorder(),
                alignLabelWithHint: true,
              ),
              style: const TextStyle(
                fontFamily: 'monospace',
                fontFamilyFallback: <String>['Menlo', 'Consolas', 'Courier'],
              ),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 16),
            FilledButton.icon(
              key: const ValueKey('rules-paste-import-commit'),
              onPressed: (!_canImport || state.isImporting)
                  ? null
                  : () => _onImport(context, ctrl),
              icon: state.isImporting
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.download_done_outlined),
              label: const Text('Import rule'),
            ),
            const SizedBox(height: 24),
          ],
        ),
      ),
    );
  }

  Future<void> _onImport(
    BuildContext context,
    RulesPasteImportController ctrl,
  ) async {
    final name = _name.text.trim();
    if (!UserSkillsService.isValidName(name)) {
      setState(() => _nameError =
          'Use only letters, numbers, underscores, or hyphens.');
      return;
    }
    final r = await ctrl.importRule(name: name, content: _content.text);
    if (!context.mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    switch (r) {
      case ImportRulesOk(:final created, :final skippedDuplicate, :final failed):
        final String message;
        if (created > 0) {
          message = 'Imported the rule.';
        } else if (skippedDuplicate > 0) {
          message = 'A rule named "$name" already exists — left it untouched.';
        } else if (failed > 0) {
          message = "Couldn't import the rule. Check the name and try again.";
        } else {
          message = 'Nothing to import.';
        }
        messenger.showSnackBar(SnackBar(content: Text(message)));
      case ImportRulesUnauthorized():
        messenger.showSnackBar(
          const SnackBar(
            content: Text('Your session expired. Please sign in again.'),
          ),
        );
      case ImportRulesError(:final message):
        messenger.showSnackBar(SnackBar(content: Text(message)));
    }
  }
}
