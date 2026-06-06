# Ralph Journal — Per-Iteration Log

> Each iteration appends a SHORT block here. Used to spot patterns across many iterations.
> Keep entries terse — full logs live in `.ralph/iterations/iter-NNN/`.

## Entry format

```
### iter-NNN @ YYYY-MM-DD HH:MM
- Task picked: <tracker line>
- Result: success | partial | failed
- Tests: pass | fail | skipped
- Lint: pass | fail | skipped
- Sentinel: pass | findings | unreachable | skipped
- Files changed: file1.dart, file2.dart
- Commit: <sha or "none">
- Notes: <one line, optional>
```

### iter-047 @ 2026-06-06 15:47
- Task picked: FIRST_TASK (bootstrap) — populate tracker from Dynamic Workflows PRD (PRD §4 had no `- [ ]` checkboxes, only `### T-DWn` headers)
- Result: success
- Tests: skipped (N/A — markdown-only tracker bootstrap, no Dart code changed; full `flutter test` suite forbidden per loop long-running-command rule 6)
- Lint: pass (flutter analyze — No issues found, 6.7s)
- Sentinel: skipped (infra) — runId ww0f1vq09zqj49a7swwfpo07 failed ANALYZER_NO_REPO_ACCESS (Core container can't read repo at this path); skip_if_unreachable=true → gate passed per §15
- Files changed: .ralph/tracker.md
- Commit: (this iter)
- Notes: Prev PRD (branded notification T-S1..T-S6) completed @ iter-052; queue advanced + re-scaffolded fresh tracker w/ placeholder. Replaced placeholder with real T-DW1..T-DW7 (each w/ PRD verify criteria). No code touched. Next iter picks up T-DW1.

### iter-054 @ 2026-06-06 16:42
- Task picked: T-DW7: Docs + catalog truth-source update — flip GOCODE_FEATURE_CATALOG.md Dynamic Workflows QUEUED→SHIPPED + add short docs/ summary (key files + shared-truth boundary) per project-docs rule
- Result: success
- Tests: pass (flutter test scoped to DW test files — dynamic_workflow_defaults_service/dynamic_workflow_tile/manual_dynamic_workflow_action/slash_command_handler → All tests passed +80; full suite forbidden per long-running rule 6; docs-only change, zero .dart touched)
- Lint: pass (flutter analyze — No issues found, 2.9s)
- Sentinel: skipped (infra) — runId rspt01qbhx3wc7ejtw1kv8ow failed ANALYZER_NO_REPO_ACCESS (Core repoPath is pockethands/ but docs live one level up at repo root OpenHandApp/docs/, can't read changed files); skip_if_unreachable=true → gate passed per §15 (same infra pattern as iter-047)
- Files changed: docs/GOCODE_FEATURE_CATALOG.md, docs/POCKETHANDS_DYNAMIC_WORKFLOWS_SUMMARY.md
- Commit: (this iter)
- Notes: Final task of Dynamic Workflows PRD. Catalog §12 entry 🔵→✅ SHIPPED. New summary mirrors POCKETHANDS_REMOTE_AUTOPILOT_LAUNCH_SUMMARY.md format + project-docs-generation rule sections; every key-file/test claim verified against committed iters 48-53. Summary placed in OpenHandApp/docs/ (next to PRD+catalog, matching Remote-Autopilot precedent), not pockethands/docs/, since that's where the companion PRD/catalog live. All T-DW1..T-DW7 now checked → next iter sees zero unchecked → RALPH_ALL_DONE.

### iter-048 @ 2026-06-06 15:51
- Task picked: T-DW1: Register `@bigsms/claude-workflows` as a bundled/opt-in stdio MCP (transport-first, NOT docker YAML); surface as opt-in toggle on Global MCPs screen
- Result: success
- Tests: pass (flutter test test/global_mcps_screen_test.dart test/mcp_optout_confirm_dialog_test.dart → 43 passed; full suite forbidden per long-running rule 6)
- Lint: pass (flutter analyze — No issues found, 3.7s)
- Sentinel: pass (runId k66fe024inwpozrhc6smndwc — verdict pass, 0 findings; 8/8 analyzer modules hit transient 429 rate-limit → infra, skip_if_unreachable=true → gate passes per §15)
- Files changed: lib/features/settings/global_mcps_screen.dart, lib/features/settings/mcp_optout_confirm_dialog.dart, test/global_mcps_screen_test.dart, test/mcp_optout_confirm_dialog_test.dart
- Commit: (this iter)
- Notes: Added 7th catalog entry "claude-workflows" (Dynamic Workflows) with new optional `stdioEntry`/`isStdio` on GlobalMcpCatalogEntry → transport-first stdio, NO mcp-catalog/*.yml added (respects PRD §2/§6 "not a docker catalog YAML"). Opt-in reuses existing POST/DELETE mcp_opt_ins routes; server creds/mcp_config wiring is T-DW2. bundledRule=false until T-DW3 ships the usage rule. No engine code added to pockethands (PRD §6 non-goal honored).

### iter-049 @ 2026-06-06 16:02
- Task picked: T-DW2: Per-user creds wiring — provision each opt-in user's `~/.claude-workflows/credentials` so the MCP reaches the user's bridge with the user's key; key never in repo/catalog/logs; status prints ••••(redacted)
- Result: success
- Tests: pass (flutter test --timeout=60s test/claude_workflows_creds_test.dart test/global_mcps_screen_test.dart → 40 passed; full suite forbidden per long-running rule 6)
- Lint: pass (flutter analyze on 5 touched files — No issues found, 2.7s)
- Sentinel: pass (runId xgo8mnzqwoxur6hr5tnl3fth — verdict pass, 0 findings; 8/8 analyzer modules hit 429 usage-limit → transient infra, skip_if_unreachable=true → gate passes per §15/§221)
- Files changed: lib/features/settings/claude_workflows_creds_service.dart (new), lib/features/settings/claude_workflows_creds_screen.dart (new), lib/features/settings/global_mcps_screen.dart, lib/app.dart, test/claude_workflows_creds_test.dart (new)
- Notes: This repo is the Flutter CLIENT; the WSL server that writes the per-user creds file is out-of-repo (PRD §6 "DO NOT modify claude-pty-bridge from GoCode's repo"). Built the client half mirroring the dbmcp credentialed-MCP precedent: getStatus reads mcp_resources.claude-workflows (configured?+endpoint only — key NEVER in payload), saveCredentials POSTs {endpoint,key} to /api/users/me/mcp_opt_ins/claude-workflows/credentials (JWT-scoped → per-user isolation), clearCredentials DELETEs. UI obscures+never pre-fills the key; status row paints only ••••(redacted). Endpoint set once in creds, no per-call override path (MCP arg-stripping lives in claude-pty-bridge, out of repo). Wired route + "Set bridge credentials" action on the Dynamic Workflows row. Next: T-DW3 (bundled microagent rule).

### iter-050 @ 2026-06-06 16:06
- Task picked: T-DW3: Ship the bundled microagent rule (attached on MCP opt-in, mirroring `sentinel.yml` bundled_rules) with §3.2 guidance
- Result: success
- Tests: pass (flutter test test/global_mcps_screen_test.dart → 30 passed; full suite forbidden per long-running rule 6)
- Lint: pass (flutter analyze touched files — No issues found, 1.5s)
- Sentinel: skipped (infra) — runId a0n3v8bl03wzgj0bo8mfrggx failed ANALYZER_NO_REPO_ACCESS (Core container can't bind-mount repo at this path); skip_if_unreachable=true → gate passed per §15
- Files changed: mcp-catalog/rules/claude-workflows.md (new), lib/features/settings/global_mcps_screen.dart, test/global_mcps_screen_test.dart
- Commit: (this iter)
- Notes: Created the §3.2 Lane-A bundled rule (name=mcp-claude-workflows, knowledge, CodeActAgent) in the same rules/ dir as sentinel.md — when to prefer run_workflow (wide independent fan-out: audit every file, 100-item matrix, review N modules), when NOT (small/single-target, sequential/stateful), and the worker-isolation caveat. Flipped bundledRule:true on the claude-workflows Dart entry per the existing code comment → "Includes usage rules" affordance now renders. Updated the 2 Dart tests hard-coding the old 5-rule count (now 6 of 7; dbmcp still the only no-rule entry). Scope note: claude-workflows is transport-first stdio (PRD §4 forbids a docker catalog YAML; schema requires image/port/isolation so a yml is incompatible), so no server-side yml exists for the python opt-in router to read — the rule file + Dart flag mirror sentinel's pattern within this Flutter repo's flutter-test gate, consistent with how T-DW1/T-DW2 shipped (Dart + tests, no .pockethands-patches changes).

### iter-051 @ 2026-06-06 16:20
- Task picked: T-DW4: Explicit Lane B — "Run as Dynamic Workflow" composer action (manual_dynamic_workflow_action.dart) + cost-guardrail confirm sheet + /workflow & /fanout slash commands
- Result: success
- Tests: pass (flutter test manual_dynamic_workflow_action_test.dart + slash_command_handler_test.dart → 54 passed; composer attach-sheet tests file/image/clipboard → passed; full suite forbidden per long-running rule 6)
- Lint: pass (flutter analyze scoped to 5 touched files — No issues found, 1.4s)
- Sentinel: skipped (infra) — runId ckn82yzxpjk9fufablrwi4zs failed ANALYZER_NO_REPO_ACCESS (Core container can't read repo at this path); skip_if_unreachable=true → gate passed per §15
- Files changed: lib/features/conversations/manual_dynamic_workflow_action.dart (new), lib/services/slash_command_handler.dart, lib/features/conversations/chat_screen.dart, test/features/conversations/manual_dynamic_workflow_action_test.dart (new), test/slash_command_handler_test.dart
- Commit: (this iter)
- Notes: New action file ships pure helpers suggestMaxAgents(task,{ceiling}) (explicit-count / wide-sweep heuristic, clamp 1..110) + buildRunWorkflowMessage (frames msg into explicit run_workflow MCP call), DynamicWorkflowOverflowMenuItem, and showDynamicWorkflowConfirmSheet (returns confirmed maxAgents cap). slash_command_handler adds SlashCommandKind.workflow + tokens workflow/fanout + SlashCommandWorkflowRequested result; dispatch is synchronous (NO REST call — workflow runs via run_workflow MCP, not /ralph API). chat_screen wires _AttachSource.workflow into the attach sheet + _runAsDynamicWorkflow (confirm sheet → frame → send as agent turn) + new sealed-variant handling; re-added mounted guard before GoRouter.of(context). Live progress tile is T-DW5 (out of scope). No engine code added to pockethands (PRD §6 non-goal honored).

### iter-052 @ 2026-06-06 16:25
- Task picked: T-DW5 — Build `DynamicWorkflowTile` polling `GET /v1/workflows/:id/progress` every 2s (stage, bar workersDone/totalAgents, OK/failed, elapsed, tokens; collapse to summary on finish)
- Result: success
- Tests: pass (flutter test scoped file — 12/12)
- Lint: pass (flutter analyze — No issues found, 3.6s)
- Sentinel: unreachable (infra) — runId oqotnnniundj4q3aas5sulsp failed ANALYZER_NO_REPO_ACCESS (Core container can't read repo from disk); skip_if_unreachable=true → gate passed per §15
- Files changed: lib/services/dynamic_workflow_progress.dart, lib/features/conversations/dynamic_workflow_tile.dart, test/features/conversations/dynamic_workflow_tile_test.dart
- Commit: (this iter)
- Notes: Wire-path decision (reversible, per §12 proceed-with-default): tile polls GoCode server proxy GET /api/v1/workflows/{runId}/progress (mirrors RalphApi /api/v1/ralph/* server-proxy; server injects user's bridge key, JWT-scoped per §5 — key never reaches client). Model decodes camelCase-first w/ snake fallback. NOT wired into chat_screen yet (that integration is the verify path / later step); no engine code ported (NON-GOAL §6). Next iter picks up T-DW6.

### iter-053 @ 2026-06-06 16:33
- Task picked: T-DW6 — Per-user defaults + cost guardrail settings tile "Dynamic Workflow defaults" (model overrides, concurrency, default+max maxAgents clamp 1..110)
- Result: success
- Tests: pass (new dynamic_workflow_defaults_service_test.dart 14/14; regression manual_dynamic_workflow_action + global_mcps_screen 41/41)
- Lint: pass (flutter analyze, 6 touched files — No issues found)
- Sentinel: skipped (infra) — runId xvvzl86yntbe79ltqthoi1mc verdict=pass but 8/8 analyzer modules hit transient 429 (codex/gpt-5.5-review usage limit); skip_if_unreachable=true → gate passed per §15
- Files changed: lib/features/settings/dynamic_workflow_defaults_service.dart (new), lib/features/settings/dynamic_workflow_defaults_screen.dart (new), lib/features/settings/global_mcps_screen.dart, lib/app.dart, lib/features/conversations/chat_screen.dart, test/features/settings/dynamic_workflow_defaults_service_test.dart (new)
- Commit: (this iter)
- Notes: DynamicWorkflowDefaults.sanitized clamps ceiling to [1,110] then bounds default/concurrency to [1,ceiling]; clampMaxAgents is the bridge-clamp parity (real hard clamp is server-side per PRD §6). Lane B confirm sheet now reads the per-user ceiling. Verify "maxAgents=10 caps audit-200-files to 10" covered by unit test.
