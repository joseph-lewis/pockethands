# Ralph Tracker — Acceptance Checklist

> The loop picks the FIRST unchecked box every iteration. Order matters.
> Each item must be **independently verifiable** — passing tests + lint should be possible per task.
> The loop only checks a box when ALL guardrails pass for that task.

## Tasks

<!-- TASKS_START -->
- [x] FIRST_TASK: Fill this in. The PRD had no checkboxes — edit .ralph/tracker.md and add real, independently-verifiable tasks before running the loop.

> Tasks below are transcribed from `.ralph/prd.md` (POCKETHANDS LLM Profiles overhaul). §2 details T-LP-1..7 + T-LP-14; Phases E/F/G (T-LP-8..13) are decomposed from the PRD body (AC-3/6/7/8/9, §0.1, §3.2–3.5, §4.4, §6). ~14 client-side commits, ≤150 lines each. All ACs in PRD §1 are the binding contract; task rows set ordering. NAV_OVERHAUL is a hard predecessor (PRD §3.6) — assume it has landed.

### Phase A — Foundations
- [x] T-LP-1: Delete dead `kDefaultProfileBaseUrl` constant (lines 45-46) + stale comments in `pockethands/lib/features/settings/llm_profiles/llm_profiles_screen.dart`; `flutter analyze` clean. (PRD §0.4, AC-11; ≤30 lines)
- [ ] T-LP-2: Create `pockethands/lib/features/settings/llm_profiles/llm_provider.dart` — `LlmProvider` enum + `LlmProviderTemplate` + `kBuiltInProviders` (5 verified templates: Anthropic/OpenAI/Google/OpenRouter/Other-compatible). Unit test `test/features/settings/llm_profiles/llm_provider_test.dart` asserts each template's URL parses & fields non-empty. (AC-1, AC-2; ≤90 lines)

### Phase B — Model discovery service
- [ ] T-LP-3: Create `pockethands/lib/features/settings/llm_profiles/model_discovery_service.dart` — single `discover({provider, baseUrl, apiKey, cancelToken})` entry, per-provider adapters (OpenAI/OpenRouter/Other = `<base>/v1/models` Bearer, double-`/v1` safe; Anthropic = `api.anthropic.com/v1/models` x-api-key+anthropic-version; Google = `generativelanguage.googleapis.com/v1beta/models?key=` never-logged), 5s/8s timeouts, sealed `ModelDiscoveryResult` (Ok/Unauthorized/Unsupported/Error) with human-readable messages. (AC-4, AC-5, §0.2; ≤140 lines)
- [ ] T-LP-4: Unit tests `test/features/settings/llm_profiles/model_discovery_service_test.dart` — OpenAI/Anthropic/Google happy paths, double-`/v1`, 401→Unauthorized, 404/malformed→Unsupported, timeout→Error, and API-key-never-in-error-message regression. (AC-10; ≤140 lines)

### Phase C — Provider picker screen
- [ ] T-LP-5: Create `pockethands/lib/features/settings/llm_profiles/provider_picker_screen.dart` — route `/settings/profiles/new`, AppBar "Add LLM provider", 5 `ListTile`s (icon/title/subtitle/chevron) from `kBuiltInProviders`; tile tap pushes credentials form with typed provider arg. Widget tests for render + tap dispatch. (AC-1; ≤130 lines)
- [ ] T-LP-6: Update `llm_profiles_screen.dart` so FAB pushes `ProviderPickerScreen` (edit dialog stays for EDIT only); empty-state CTA → "Connect your first LLM provider" pushing picker; register new route in `app.dart`. Widget test: tap FAB → picker pushed. (AC-1, AC-7; ≤90 lines)

### Phase D — BYOK credentials form + discovery + multi-select
- [ ] T-LP-7: Create `pockethands/lib/features/settings/llm_profiles/provider_credentials_screen.dart` — route `/settings/profiles/new/byok/{providerId}`, dynamic title, fields Base URL (pre-filled, hidden for Anthropic/Google) + obscured API Key w/ show-hide + key-help link; "Connect" runs discovery → Ok pushes multi-select (T-LP-8), Unauthorized snackbar, Unsupported/0/Error auto-falls-back to manual model-id entry + create-one-profile. Widget tests happy + fallback. (AC-2, AC-4, AC-5; ≤150 lines)
- [ ] T-LP-8: Create multi-select model-list screen (route `/settings/profiles/new/select-models`) — checkbox-per-model list, debounced search filter, "Select all" removed for >50 entries, "Create profiles" creates one profile per selected model via sequential POSTs with auto-derived names (model id → name, `-2`/`-3` collision suffixes via pre-flight GET `/settings/profiles`), plus "Switch to manual model entry" link. Widget tests. (AC-4, AC-6, §4.1; ≤150 lines)

### Phase E — Anthropic Console OAuth (flag-gated)
- [ ] T-LP-9: Create `anthropic_oauth_flag.dart` (`const bool kAnthropicConsoleOauthEnabled = false`) + `anthropic_oauth_service.dart` (PKCE: authorize `platform.claude.com/oauth/authorize` scope `org:create_api_key`, exchange at `/v1/oauth/token`, mint key `POST api.anthropic.com/v1/api_keys`, discard OAuth token; `TODO_REGISTER_WITH_ANTHROPIC` client_id placeholder + §3.5 runbook comment block). Unit test mocks code-exchange + key-mint end-to-end (no live Anthropic). (AC-8, AC-9, §3.2-3.5; ≤140 lines)
- [ ] T-LP-10: Wire the Anthropic tile to present two sub-options — "Sign in with Anthropic Console" (gated by `kAnthropicConsoleOauthEnabled`, OAuth→mint→save→discovery) and "Paste API key" (BYOK); on OAuth failure fall back to paste w/ snackbar. Widget test: flag-off shows only "Paste API key". (AC-3, AC-9, §4.2; ≤120 lines)

### Phase F — Name field hide / lock
- [ ] T-LP-11: Hide the Name field from the create flow; auto-derive each profile name from its model id (`openai/cp/claude-opus-4-7` → `claude-opus-4-7`); drop the now-unreachable slash-rejection validator. (AC-6, §0.3; ≤90 lines)
- [ ] T-LP-12: Edit mode in `llm_profiles_screen.dart` renders Name as a non-editable `Chip` with tooltip "Name is auto-managed; create a new profile to change it.", keeps Model field editable, and legacy profiles still render/edit correctly. Widget tests for locked-name + editable-model + legacy render. (AC-6, AC-7; ≤120 lines)

### Phase G — DefaultModelStep onboarding (optional expansion)
- [ ] T-LP-13: Expand the no-op `default_model_step.dart` onboarding card to route into the new Add-LLM-provider flow (provider picker); if FIRST_RUN_AND_DISCOVERY's boot-time JWT validation has not landed, keep it a documented thin entry point and do NOT edit `auth_controller.dart` (PRD §0 predecessor note). Widget test. (PRD §6 Phase G, §0; ≤120 lines)

### Phase H — Verification + Sentinel review
- [ ] T-LP-14: `flutter analyze` clean + `flutter test` (scoped to touched test files) all pass + `flutter build apk` build-only (NO emulator install per Joseph's E2E policy); write `docs/test-reports/<date>-llm-profiles-joseph-e2e-script.md` (6-step manual checklist from PRD T-LP-14) marked `[DEFERRED — Joseph runs E2E]`; Sentinel review on consolidated diff w/ added-vs-deferred summary. (AC-10, AC-11; ≤100 lines)
<!-- TASKS_END -->

## When all boxes are checked

The loop will:
1. Run a final full-suite test + lint pass.
2. Commit a "ralph: all tasks complete" message.
3. Write a summary to `.ralph/SUMMARY.md` with stats.
4. Exit cleanly. The driver sees zero unchecked tasks and stops spawning iters.
