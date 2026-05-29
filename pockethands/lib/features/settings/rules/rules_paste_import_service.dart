// Phone-side "Paste/upload rules" import — PRD §7.2 (tracker T8).
//
// §7.2: "Paste / upload rules — user pastes markdown or uploads `.md` files;
// each becomes a user microagent via the existing `PUT /api/v1/user-skills/
// {name}`." The MCP half of §7.2 (Paste MCP JSON) shipped in T7; this is the
// rules half.
//
// The one hard rule (§7.1 / §7.3): **dedup by filename, never overwrite** —
// "exactly what `agent_config_import.core` already does". The underlying
// endpoint `PUT /api/v1/user-skills/{name}` is create-OR-update (there is no
// separate POST — see `UserSkillsService.save`), so a naive PUT would clobber a
// user's existing rule of the same name. This service guards that: it lists the
// caller's current microagents first and SKIPS any pasted rule whose name
// already exists, only PUTting the genuinely-new ones. A user's hand-written
// rule is therefore never overwritten by an import.
//
// Per-user isolation: every call rides the active account's JWT through the
// injected `UserSkillsService` (built on `authenticatedDioProvider`), so an
// import only ever reads/writes the caller's own `~/.openhands/users/<id>/
// microagents/` directory — AGENTS.md rule #3 / PRD §8.

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'user_skills_service.dart';

/// One rule queued for import: its microagent [name] (no `.md`) and the raw
/// markdown [content] (may include YAML frontmatter — the server parses it).
typedef PasteRule = ({String name, String content});

/// Outcome of [RulesPasteImportService.importRules].
sealed class ImportRulesResult {
  const ImportRulesResult();
}

/// The import completed.
///
/// - [created] — rules that were genuinely new and PUT successfully.
/// - [skippedDuplicate] — rules skipped because a microagent of that name
///   already existed (the never-overwrite guarantee, §7.1/§7.3).
/// - [failed] — rules that could not be saved (invalid name or a server error
///   on the individual PUT); their human-readable reasons are in [failures].
class ImportRulesOk extends ImportRulesResult {
  const ImportRulesOk({
    required this.created,
    required this.skippedDuplicate,
    this.failed = 0,
    this.failures = const <String>[],
  });

  final int created;
  final int skippedDuplicate;
  final int failed;
  final List<String> failures;
}

/// 401/403 while listing existing rules or while PUTting a new one.
class ImportRulesUnauthorized extends ImportRulesResult {
  const ImportRulesUnauthorized();
}

/// A failure that aborted the whole import before any write — e.g. the initial
/// `GET /user-skills` (needed for the dedup check) failed, so we can't safely
/// decide what's a duplicate.
class ImportRulesError extends ImportRulesResult {
  const ImportRulesError(this.message);
  final String message;
}

class RulesPasteImportService {
  RulesPasteImportService({required UserSkillsService skills})
      : _skills = skills;

  final UserSkillsService _skills;

  /// Import [rules] into the caller's microagents, deduping by filename and
  /// never overwriting an existing rule (§7.1/§7.3).
  ///
  /// Algorithm:
  ///   1. List the caller's current microagents (the dedup baseline). If this
  ///      fails we abort — we must NOT fall back to a blind PUT, because that
  ///      would risk overwriting a rule we simply couldn't see.
  ///   2. For each pasted rule, in order:
  ///      - reject a blank/invalid name (counts as [ImportRulesOk.failed]);
  ///      - if the name already exists → skip (duplicate);
  ///      - otherwise PUT it via `PUT /api/v1/user-skills/{name}` and, on
  ///        success, add the name to the seen-set so a second pasted rule with
  ///        the same name in the SAME batch is also treated as a duplicate
  ///        (idempotent within one import).
  Future<ImportRulesResult> importRules({
    required String baseUrl,
    required List<PasteRule> rules,
  }) async {
    if (rules.isEmpty) {
      return const ImportRulesOk(created: 0, skippedDuplicate: 0);
    }

    // 1. Establish the dedup baseline.
    final listed = await _skills.list(baseUrl: baseUrl);
    final Set<String> existing;
    switch (listed) {
      case ListUserSkillsOk(:final skills):
        existing = <String>{for (final s in skills) _key(s.name)};
      case ListUserSkillsUnauthorized():
        return const ImportRulesUnauthorized();
      case ListUserSkillsError(:final message):
        return ImportRulesError(
          'Could not read your existing rules to avoid overwriting them: '
          '$message',
        );
    }

    // 2. Create the new ones; skip duplicates; never overwrite.
    var created = 0;
    var skippedDuplicate = 0;
    final failures = <String>[];
    for (final rule in rules) {
      final name = rule.name.trim();
      if (name.isEmpty || !UserSkillsService.isValidName(name)) {
        failures.add(
          '"${rule.name}" — name must use only letters, numbers, '
          'underscores, or hyphens.',
        );
        continue;
      }
      if (existing.contains(_key(name))) {
        skippedDuplicate++;
        continue;
      }
      final saved = await _skills.save(
        baseUrl: baseUrl,
        name: name,
        content: rule.content,
      );
      switch (saved) {
        case SaveUserSkillOk():
          created++;
          existing.add(_key(name)); // guard against in-batch duplicates
        case SaveUserSkillUnauthorized():
          return const ImportRulesUnauthorized();
        case SaveUserSkillError(:final message):
          failures.add('"$name" — $message');
      }
    }

    return ImportRulesOk(
      created: created,
      skippedDuplicate: skippedDuplicate,
      failed: failures.length,
      failures: List<String>.unmodifiable(failures),
    );
  }

  /// Dedup key for a rule name. The server sanitizes the name and appends
  /// `.md`; we compare case-insensitively on the trimmed name so a paste of
  /// "Sentinel" doesn't slip past an existing "sentinel".
  static String _key(String name) => name.trim().toLowerCase();
}

/// Riverpod-injectable singleton, built on top of [UserSkillsService] so every
/// request carries the active account's JWT (PRD §3.6). Tests override this
/// provider with a fake to exercise the dedup logic without a live server.
final rulesPasteImportServiceProvider =
    Provider<RulesPasteImportService>((ref) {
  return RulesPasteImportService(skills: ref.watch(userSkillsServiceProvider));
});
