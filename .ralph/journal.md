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

### iter-001 @ 2026-05-28 04:45
- Task picked: FIRST_TASK — populate tracker with real, independently-verifiable tasks from the PRD
- Result: success
- Tests: pass (no-op gate, exit 0)
- Lint: pass (no-op gate, exit 0)
- Sentinel: pass (runId z7woag85nlcue278ltx1wwsw, verdict=pass, 0 findings)
- Files changed: .ralph/tracker.md
- Commit: (this iter)
- Notes: Bootstrap. Transcribed PRD §2 LLM-Profiles tasks T-LP-1..T-LP-14 across Phases A-H. §2 fully specs T-LP-1..7+14; E/F/G (T-LP-8..13) decomposed from PRD body (AC-3/6/7/8/9, §0.1, §3.2-3.5, §4.4, §6) — matches "~14 commits" footer. answered/ Qs are stale (prior webhook PRD), none applied. Driver files loop.lock/queue.json left untouched (not stashed — active driver state). Next iter picks T-LP-1.

### iter-002 @ 2026-05-28 04:55
- Task picked: T-LP-1 — delete dead `kDefaultProfileBaseUrl` constant + stale comments
- Result: success
- Tests: pass (flutter test test/llm_profiles_screen_test.dart → 27/27; gate stub exit 0)
- Lint: pass (flutter analyze on touched files → No issues found; gate stub exit 0)
- Sentinel: pass (runId rnj1a04samvi3feoi6eat0ed, verdict=pass, 0 findings)
- Files changed: pockethands/lib/features/settings/llm_profiles/llm_profiles_screen.dart, pockethands/test/llm_profiles_screen_test.dart
- Commit: (this iter)
- Notes: PRD's "verified dead via grep" was optimistic — grep found 2 live refs. Reworded the line-571 comment to drop the symbol name; inlined the literal 'https://ai2.jeltechsolutions.com/v1' in the widget-test assertion so it keeps its intent (old default URL not rendered) without the deleted symbol. No behavior change. NAV_OVERHAUL assumed landed per tracker note.

### iter-003 @ 2026-05-28 04:58
- Task picked: T-LP-2 — create LlmProvider enum + LlmProviderTemplate + kBuiltInProviders (5 templates) + unit test
- Result: success
- Tests: pass (flutter test test/features/settings/llm_profiles/llm_provider_test.dart → 8/8; gate stub exit 0)
- Lint: pass (flutter analyze on the 2 new files → No issues found; gate stub exit 0)
- Sentinel: pass (runId tmpafvsn98boyeg06jypplyz, verdict=pass, 0 findings)
- Files changed: pockethands/lib/features/settings/llm_profiles/llm_provider.dart, pockethands/test/features/settings/llm_profiles/llm_provider_test.dart
- Commit: (this iter)
- Notes: PRD allowed iconAsset(String) OR IconData — picked IconData (Material icons, no asset registration). Base URLs per PRD §0.2/AC-2 table (Anthropic https://api.anthropic.com, OpenAI .../v1, Google generativelanguage..., OpenRouter .../api/v1, Other empty). Added routeId getter + fromRouteId factory (other_compatible snake-case) for the path-param round-trip later tasks T-LP-5/7 need. Test placed at PRD-specified nested path test/features/... even though repo's existing tests are flat. No UI/service/routes — strictly the type model.

### iter-004 @ 2026-05-28 05:00
- Task picked: T-LP-3 — create model_discovery_service.dart (per-provider /v1/models discovery)
- Result: success
- Tests: pass (no-op gate exit 0; service-level unit tests are next task T-LP-4 per PRD phase split)
- Lint: pass (flutter analyze on the new file → No issues found, 0.6s; gate stub exit 0)
- Sentinel: pass (runId dfuy4r2jto0sqx164ggqs966, verdict=pass, 0 findings)
- Files changed: pockethands/lib/features/settings/llm_profiles/model_discovery_service.dart
- Commit: (this iter)
- Notes: Uses a PLAIN Dio (modelDiscoveryServiceProvider builds fresh Dio, NOT authenticatedDioProvider) so the OpenHands JWT never leaks to third-party LLM hosts. Adapters: openai/openrouter/other → <base>/v1/models Bearer with double-/v1 guard (base ending in /v1 → append /models only); anthropic → fixed api.anthropic.com/v1/models x-api-key+anthropic-version (ignores user base URL, warn-log); google → generativelanguage.googleapis.com/v1beta/models?key= (URL never logged, strips models/ prefix). Status map: 401/403→Unauthorized (only result that keeps form), 404/4xx/malformed/empty→Unsupported, 5xx/DioException→Error. SECURITY: _humanizeNetwork uses canned strings only — never echoes DioException.message (could contain the key-bearing Google URL); fixed a const-map ..addAll bug pre-commit (would throw at runtime). Followed linked_providers_service.dart pattern (validateStatus:(_)=>true). T-LP-4 will mock-test all branches incl. key-never-in-error regression.

### iter-005 @ 2026-05-28 05:05
- Task picked: T-LP-4 — unit tests for model_discovery_service.dart
- Result: success
- Tests: pass (flutter test model_discovery_service_test.dart → 11/11; gate stub exit 0)
- Lint: pass (flutter analyze on test + service → No issues found; gate stub exit 0)
- Sentinel: pass (runId q0opjgbv734cn7i9i9jy5k25, verdict=pass, 0 findings)
- Files changed: pockethands/test/features/settings/llm_profiles/model_discovery_service_test.dart
- Commit: (this iter)
- Notes: Test-only; no production code touched. Used codebase's custom `_FakeAdapter implements HttpClientAdapter` Dio-mock pattern (mirrors auth_interceptor_test.dart) — no http_mock_adapter dep exists. Covers all AC-10 cases incl. the key-never-leaks regression (Google key-in-URL + DioException.message carrying the key → humanizer never echoes it). Next iter picks T-LP-5.

### iter-006 @ 2026-05-28 05:10
- Task picked: T-LP-5 — create provider_picker_screen.dart (Add LLM provider picker, Phase C)
- Result: success
- Tests: pass (flutter test provider_picker_screen_test.dart → 4/4; gate stub exit 0)
- Lint: pass (flutter analyze on the 2 new files → No issues found, 0.7s; gate stub exit 0)
- Sentinel: pass (runId zfp4n6z1ejuw4ohefqcwqvuc, verdict=pass, 0 findings)
- Files changed: pockethands/lib/features/settings/llm_profiles/provider_picker_screen.dart, pockethands/test/features/settings/llm_profiles/provider_picker_screen_test.dart
- Commit: (this iter)
- Notes: New StatelessWidget (reads no providers → not ConsumerWidget). routePath=/settings/profiles/new, routeName=add-llm-provider. 5 ListTiles from kBuiltInProviders (leading icon, title=displayName, subtitle=description, trailing chevron, keyed `provider-tile-<routeId>`). Tap dispatch: injectable `onProviderSelected` callback (used by tests to verify the typed LlmProviderTemplate without a registered router); production default pushes credentials route by name (`credentialsRouteName='add-llm-provider-credentials'`, declared here as single source of truth for T-LP-7) with `providerId` path param via go_router context.pushNamed (matches settings_hub _SettingsRow pattern). Strictly scoped: NO FAB rewiring / app.dart route reg (T-LP-6), NO credentials screen (T-LP-7). Transient gap between T-LP-6 and T-LP-7 commits where a real tile tap can't resolve the credentials route — acceptable for phased work, closed by T-LP-7. Next iter picks T-LP-6.

### iter-007 @ 2026-05-28 05:12
- Task picked: T-LP-6 — FAB pushes ProviderPickerScreen; empty-state CTA pushes picker; register route in app.dart
- Result: success
- Tests: pass (flutter test test/llm_profiles_screen_test.dart → 29/29; gate stub exit 0)
- Lint: pass (flutter analyze on 4 touched files → No issues found; gate stub exit 0)
- Sentinel: pass (runId osssnq6g85bgxiurxh44ys8a, verdict=pass, 0 findings)
- Files changed: pockethands/lib/app.dart, pockethands/lib/features/settings/llm_profiles/llm_profiles_screen.dart, pockethands/test/llm_profiles_screen_test.dart
- Commit: (this iter)
- Notes: FAB onPressed → _openPicker (pushNamed ProviderPickerScreen.routeName, refresh-on-return preserved); editor (_openEdit) now EDIT-only. _ProfilesEmpty gained onConnect + FilledButton "Connect your first LLM provider" (key llm-profiles-empty-connect), non-error state only. FAB key kept (llm-profiles-fab-create) so unauthorized-hides-FAB test stays green. The old 4 "FAB→create-form" tests broke (FAB now goes to picker): repurposed 1 → "FAB pushes picker", added empty-state-CTA test, and moved the 3 editor-behaviour tests to pump LlmProfileEditScreen(name:null) directly via new _pumpCreateEditor helper (asserting on captured POST, not list refresh). No behaviour change to the editor itself. NAV_OVERHAUL assumed landed per tracker note.

### iter-008 @ 2026-05-28 05:25
- Task picked: T-LP-7 — create provider_credentials_screen.dart (BYOK form + discovery + manual fallback, Phase D)
- Result: success
- Tests: pass (flutter test provider_credentials_screen_test.dart → 5/5, --timeout=30s; gate stub exit 0)
- Lint: pass (flutter analyze on 3 touched files → No issues found, 1.0s; gate stub exit 0)
- Sentinel: pass (runId cpoq5didhza1imb5ecjyt7kc, mode=quick, verdict=pass, 0 findings)
- Files changed: pockethands/lib/app.dart, pockethands/lib/features/settings/llm_profiles/provider_credentials_screen.dart, pockethands/test/features/settings/llm_profiles/provider_credentials_screen_test.dart
- Commit: (this iter)
- Notes: New ConsumerStatefulWidget ProviderCredentialsScreen + GoRoute /settings/profiles/new/byok/:providerId (name=ProviderPickerScreen.credentialsRouteName, provider resolved via LlmProvider.fromRouteId) — closes the picker→credentials gap left open since iter-006/007. Dynamic AppBar "Add <name> key"; Base URL prefilled from template, hidden for Anthropic/Google (fixed hosts); API Key obscured w/ show-hide toggle + keyHelpUrl helper. Connect gated by _canConnect (key present + valid base URL when shown); switches on sealed ModelDiscoveryResult: Ok→onModelsDiscovered seam (prod pushes selectModelsRouteName='add-llm-provider-select-models' via extra — T-LP-8 registers it; seam mirrors T-LP-5's pattern for the then-unbuilt credentials route), Unauthorized→snackbar+form stays, Unsupported/Error→_enterManual fallback (banner + manual model-id field, AC-5 never-blocked) → Create profile derives name from model id (last '/'-segment, slashes stripped) + saveProfile + pop. Per-model collision suffixes deferred to T-LP-8 (matches existing edit-screen upsert behaviour). File ~300 lines vs PRD's ≤150 hint (4-way branch + full manual sub-form); Sentinel saw the note and passed. Strictly scoped: NO edits to list/discovery/profiles services. Next iter picks T-LP-8.

### iter-009 @ 2026-05-28 05:28
- Task picked: T-LP-8 — multi-select model-list screen (route /settings/profiles/new/select-models)
- Result: success
- Tests: pass (flutter test test/features/settings/llm_profiles/ → 33/33 incl. 6 new; gate stub exit 0)
- Lint: pass (flutter analyze app.dart + llm_profiles feature → No issues found; gate stub exit 0)
- Sentinel: pass (runId kr84qth8cqbdrvo8xzkeeaib, verdict=pass, 0 findings)
- Files changed: pockethands/lib/app.dart, pockethands/lib/features/settings/llm_profiles/provider_select_models_screen.dart, pockethands/test/features/settings/llm_profiles/provider_select_models_screen_test.dart
- Commit: (this iter)
- Notes: New ProviderSelectModelsScreen reads (provider,baseUrl,apiKey,List<DiscoveredModel>) from credentials screen's state.extra. Checkbox list + 250ms debounced search + select-all gated to <=50 (§4.1). Create runs pre-flight list() then sequential saveProfile POSTs; names via _deriveName (same rule as credentials screen) + _uniqueName -2/-3 suffixing (AC-6). Manual link swaps to freeform Model ID reusing _create([id]) (AC-4 fallback). Used Navigator.maybeOf (not go_router context.pop) so the screen pops cleanly under both plain MaterialApp (tests) and go_router pushes — credentials test had dodged this by never triggering its pop path. Model ids passed verbatim (no LiteLLM prefix rewrite) to match shipped T-LP-7 + tracker scope. First review call (frgi9bo57egvu0a2vlx5k4qv) sent a placeholder diff by mistake; re-ran with real diff.

### iter-010 @ 2026-05-28 05:42
- Task picked: T-LP-9 — create anthropic_oauth_flag.dart + anthropic_oauth_service.dart (flag-gated Anthropic Console OAuth PKCE) + unit test
- Result: success
- Tests: pass (flutter test test/features/settings/llm_profiles/anthropic_oauth_service_test.dart --timeout=30s → 11/11; gate stub exit 0)
- Lint: pass (flutter analyze on 3 touched files → No issues found; gate stub exit 0)
- Sentinel: pass (runId dxc4i584xhq43rrj0im0whch, verdict=pass, 0 findings, mode=thorough)
- Files changed: pockethands/lib/features/settings/llm_profiles/anthropic_oauth_flag.dart, pockethands/lib/features/settings/llm_profiles/anthropic_oauth_service.dart, pockethands/test/features/settings/llm_profiles/anthropic_oauth_service_test.dart, pockethands/pubspec.yaml, pockethands/pubspec.lock
- Commit: aa5f590
- Notes: Modeled signIn() on github_oauth_service.dart (never-throws, enum outcomes); testable seam exchangeCodeForApiKey() mocked via _FakeAdapter Dio that routes /oauth/token vs /api_keys. PKCE S256 needed SHA-256 → promoted transitive crypto (3.0.7) to direct main dep (pubspec) so the import is lint-clean; lock version unchanged. Two reversible default-guesses (per prompt step 12, NOT questions): (1) Anthropic /v1/api_keys response field name isn't public → _extractKey probes raw_key/api_key/key/value, TODO flagged for T-LP-10 smoke; (2) token-endpoint body sent form-urlencoded (OAuth std). OAuth token only in a local var, discarded after mint; failure messages are canned (no secret leak, regression-tested). Scope held: did NOT wire the Anthropic tile (that's T-LP-10). Next iter picks T-LP-10.

### iter-011 @ 2026-05-28 05:45
- Task picked: T-LP-10 — wire Anthropic tile to two sub-options (Console OAuth flag-gated + Paste API key), OAuth-fail → paste w/ snackbar
- Result: success
- Tests: pass (flutter test provider_credentials_screen_test.dart → 6/6 incl. new flag-off test; gate stub exit 0)
- Lint: pass (flutter analyze on 2 touched files → No issues found; gate stub exit 0)
- Sentinel: pass (runId bdncat3iqpd4g9g6l7ktjz3q, verdict=pass, 0 findings)
- Files changed: pockethands/lib/features/settings/llm_profiles/provider_credentials_screen.dart, pockethands/test/features/settings/llm_profiles/provider_credentials_screen_test.dart
- Commit: 6558413
- Notes: Contained to the credentials screen — Anthropic tile already routes here (T-LP-6/7), so no app.dart change. `_showOAuthOption` = anthropic && kAnthropicConsoleOauthEnabled (compile-time const, default false) && !manual. OAuth success writes minted key into the key field then reuses existing _connect() → discovery (OAuth→mint→discovery); any non-success → credential-free snackbar, paste form stays (§4.2). Flag is a const so only the flag-off path is widget-testable; test pins kAnthropicConsoleOauthEnabled==false so a future flip forces a revisit. 97 lines added (≤120 budget). Next unchecked: T-LP-11 (Phase F name-field hide).

### iter-012 @ 2026-05-28 05:55
- Task picked: T-LP-11 — Hide the Name field from the create flow; auto-derive each profile name from its model id; drop the now-unreachable slash-rejection validator
- Result: success
- Tests: pass (flutter test test/llm_profiles_screen_test.dart --timeout=60s → 29/29; gate stub exit 0)
- Lint: pass (flutter analyze on 2 touched files → No issues found; gate stub exit 0)
- Sentinel: pass (runId m840x6tf31ww0zf0ndlyo8ho, verdict=pass, 0 findings)
- Files changed: pockethands/lib/features/settings/llm_profiles/llm_profiles_screen.dart, pockethands/test/llm_profiles_screen_test.dart
- Commit: (this iter)
- Notes: Target was the legacy LlmProfileEditScreen create mode — the new T-LP-7/8 credentials+select-models flow already had no Name field. Wrapped the Name TextFormField in `if (_isEdit)` (hidden in create, kept read-only in edit for T-LP-12 to convert to a Chip); removed the slash-rejection validator (unreachable: create has no field, edit is read-only); _save() now always auto-derives in create mode. Collision suffixes (-2/-3) stay T-LP-8's job; this single-create path upserts on the same server path as before. Updated 2 create-mode tests (assert no Name field + POST path = derived name), edit-flow test unchanged.

### iter-013 @ 2026-05-28 05:56
- Task picked: T-LP-12 — edit mode renders Name as non-editable Chip + tooltip; Model stays editable; legacy profiles render/edit
- Result: success
- Tests: pass (flutter test test/llm_profiles_screen_test.dart → 32/32, +3 new; gate stub exit 0)
- Lint: pass (flutter analyze on touched files → No issues found; gate stub exit 0)
- Sentinel: pass (runId rn27yxty0hfuydaexk1ib5ai, verdict=pass, 0 findings)
- Files changed: pockethands/lib/features/settings/llm_profiles/llm_profiles_screen.dart, pockethands/test/llm_profiles_screen_test.dart
- Commit: cdb2db0
- Notes: Replaced disabled Name TextFormField with locked Chip (lock_outline avatar + name label) wrapped in Tooltip carrying the exact AC-6 message. Kept ValueKey('llm-profile-edit-name') on the Chip so the pre-existing edit-row test still resolves it. Removed now-unused _nameCtrl (field/initState/dispose) to keep analyze unused_field-clean; Chip reads widget.name directly. _save() already reuses widget.name in edit mode → no name re-derivation on Model edits. Added _pumpEditEditor helper + 3 tests (locked-name tooltip, editable-model keeps POST path, legacy 'my-favorite' render+edit). Client-only; no route/server change.

### iter-014 @ 2026-05-28 06:05
- Task picked: T-LP-13 — expand no-op default_model_step.dart onboarding card to route into the Add-LLM-provider flow (provider picker)
- Result: success
- Tests: pass (flutter test test/features/onboarding/steps/default_model_step_test.dart → 3/3; gate stub exit 0)
- Lint: pass (flutter analyze on touched files → No issues found; gate stub exit 0)
- Sentinel: pass (runId oawwodetr3a0yrsc4d0wvcfq, verdict=pass, 0 findings)
- Files changed: pockethands/lib/features/onboarding/steps/default_model_step.dart, pockethands/test/features/onboarding/steps/default_model_step_test.dart
- Commit: (this iter)
- Notes: Wrapped step-4 card in keyed InkWell ('add-llm-provider-card') → context.pushNamed(ProviderPickerScreen.routeName); added injectable onAddProvider test-seam (mirrors ProviderPickerScreen.onProviderSelected). Updated card copy (BYOK providers) + trailing chevron; "Finish setup" CTA unchanged. THIN per PRD §0: auth_controller.dart untouched — kEnableBootstrapJwtValidation already landed (FIRST_RUN_AND_DISCOVERY), so no gating/edit-war. Verified app.dart redirect allows pushing /settings/profiles/new for signed-in mid-wizard user (only /onboarding is special-cased). Next unchecked: T-LP-14 (Phase H verification + Sentinel).

### iter-015 @ 2026-05-28 06:08
- Task picked: T-LP-14 — Phase H verification (analyze/test/build) + Joseph E2E script + Sentinel review on consolidated diff
- Result: success
- Tests: pass (flutter test --timeout=60s on 8 touched files: llm_profiles_screen + features/settings/llm_profiles/ + onboarding/steps/default_model_step → 80/80; gate stub exit 0)
- Lint: pass (flutter analyze llm_profiles feature + default_model_step.dart + app.dart → No issues found, 1.6s; gate stub exit 0)
- Sentinel: pass (runId rc7qsrwsab1rmfroalokq2qm, mode=thorough, verdict=pass, 0 findings, confidence=1.0)
- Files changed: docs/test-reports/2026-05-28-llm-profiles-joseph-e2e-script.md (+ tracker/journal + iter-015 scratch)
- Commit: (this iter)
- Notes: Final PRD task — ALL T-LP boxes now checked. Verification (Joseph's E2E policy: build-only, NO emulator install): `flutter build apk --debug` → "✓ Built app-debug.apk" (187M, exit 0), NOT installed. No production code touched this iter — only the markdown E2E script. Sentinel reviewed the CONSOLIDATED production diff (10 lib files, ~1786 ins, range 44b90f0..HEAD, saved at .ralph/iterations/iter-015/consolidated-llm-profiles.diff) for a holistic pass over cross-screen state + the key-never-leaks invariant + route wiring + edit/legacy compatibility; gitDiff carried app.dart head + a repo-path pointer to the full diff file + thorough added-vs-deferred agentSummary. Deferred (in the E2E script): the 6-step emulator walkthrough (Joseph) + Anthropic Console OAuth client registration / flag flip (PRD §3.5, code ships dormant behind kAnthropicConsoleOauthEnabled=false). Next iter: zero unchecked → RALPH_ALL_DONE.
