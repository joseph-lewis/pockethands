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

### iter-027 @ 2026-06-06 00:11
- Task picked: Picker shows BYO-key (free options) at top, grouped, Free badges + caveats; Groq/Cerebras/NVIDIA-NIM/OpenCode-Zen added; Anthropic/OpenAI premium; OpenAI-compatible/local available.
- Result: success
- Tests: pass (47 scoped: llm_provider, provider_picker, model_discovery, credentials, select_models)
- Lint: pass (changed paths "No issues found"; full-project exit-1 is 10 pre-existing info lints in unrelated files, identical to HEAD)
- Sentinel: skipped (infra: ANALYZER_NO_REPO_ACCESS — Core could not read repo from disk; skip_if_unreachable=true)
- Files changed: llm_provider.dart, model_discovery_service.dart, provider_picker_screen.dart, llm_provider_test.dart, provider_picker_screen_test.dart
- Commit: pending
- Notes: T-F1+T-F2 combined. No server change; BYO-key only, no operator key. Grouping via LlmProviderGroup + kProviderPickerOrder. Vendor URLs/default model ids are swappable data (PRD §4 drift note).

### iter-028 @ 2026-06-06 00:30
- Task picked: A "get a free key in ~60s" wizard per free provider: deep-link → paste → validate → save with a sensible default model pre-filled.
- Result: success
- Tests: pass (13 scoped: 6 new wizard + 7 existing credentials-screen)
- Lint: pass (changed files "No issues found"; full-project exit-1 is 10 pre-existing info lints in unrelated files)
- Sentinel: pass (verdict=pass, 0 findings; reviewer hit transient 429 so passed through non-blocking. First attempt skipped on ANALYZER_NO_REPO_ACCESS — diff paths needed pockethands/ prefix stripped since repoPath is the subdir.)
- Files changed: provider_credentials_screen.dart, provider_credentials_wizard_test.dart
- Commit: 607f1aa8
- Notes: T-F3. Wizard gated on LlmProviderTemplate.freeTier; non-free providers keep the unchanged form (extracted to _buildStandardForm). Validate probes via existing modelDiscoveryServiceProvider (Ok/Unsupported→save curated defaultModelId; Unauthorized/Error→inline error; blank key rejected). Save uses existing profilesService {model,base_url,api_key} triple — NO server change. url_launcher is NOT a dep here, so "get a free key" copies keyHelpUrl to clipboard (same convention as settings_hub About rows) — reversible default, no question raised. Secondary "Pick a specific model instead" reuses _connect so wizard is never a dead end. Repo root is OpenHandApp/; docs/ changes in tree are a parallel loop's — left untouched.

### iter-029 @ 2026-06-06 00:35
- Task picked: OpenAI-compatible local-network http:// endpoint supported behind an explicit insecure-ack; key optional.
- Result: success
- Tests: pass (11 scoped credentials-screen: 4 new T-F5 + 7 existing)
- Lint: pass (touched files "No issues found"; full-project exit-1 is 10 pre-existing info lints in unrelated files, unchanged by this diff)
- Sentinel: pass (verdict=pass, 0 findings; reviewer hit transient 429 → non-blocking pass-through, same as iter-028. First attempt skipped on ANALYZER_NO_REPO_ACCESS — diff needs the pockethands/ prefix stripped since repoPath is the subdir; retried with relative paths.)
- Files changed: provider_credentials_screen.dart, provider_credentials_screen_test.dart
- Commit: pending
- Notes: T-F5. otherCompatible now gates plain http:// behind a LAN-only ack CheckboxListTile (key 'provider-credentials-insecure-http-ack'); https stays the clean default (no ack shown). _isPlainHttp derives the gate from the URL scheme so the ack appears/hides live as the user edits the base URL; _canConnect blocks http:// until acked. Base-URL helper text for otherCompatible now points at Ollama/LM Studio/vLLM/LiteLLM. Key stays OPTIONAL (no change to that path). No server change — saved triple is still {model, base_url(http), api_key?:null}. Repo root is OpenHandApp/; the pockethands/ subdir is where the Flutter app lives.

### iter-030 @ 2026-06-06 00:55
- Task picked: Fresh install has no blank LLM wall — free options + on-device-model framing; the step stays skippable; skip lands on Home with a useful nudge.
- Result: success
- Tests: pass (38 scoped: widget_test, default_model_step, provider_picker_screen)
- Lint: pass (touched files "No issues found"; full-project exit-1 is the same 10 pre-existing info lints in unrelated files as HEAD)
- Sentinel: pass (verdict=pass, 0 findings; analyzer modules hit transient 429 rate limits → non-blocking pass-through per §15)
- Files changed: default_model_step.dart, provider_picker_screen.dart, app.dart, default_model_step_test.dart, provider_picker_screen_test.dart, widget_test.dart
- Commit: b8d2b1ae
- Notes: T-F4. New-user branch = 3 one-tap choices (Quick free→picker?group=byoKeyFree; BYO key→full picker; Skip→finishOnboarding→Home nudge). Added ProviderPickerScreen.restrictToGroup + tolerant ?group parse in app.dart. Wrapped cards in Expanded+SingleChildScrollView (fixed 26px overflow). No server/auth_controller change; router still never hard-gates. On-device sub-option omitted — that PRD not shipped yet. NOTE: unrelated docs/*.md edits in tree are a parallel Ralph loop's work — deliberately NOT committed (parallel-loop hygiene).

### iter-031 @ 2026-06-06 00:55
- Task picked: Zero operator-funded keys anywhere in the codebase.
- Result: success
- Tests: pass (2 new: no_operator_funded_keys_test.dart — template scan + lib/ source scan)
- Lint: pass (No issues found on the new test file)
- Sentinel: skipped (infra: ANALYZER_NO_REPO_ACCESS — Core could not read repo from disk; skip_if_unreachable=true)
- Files changed: test/features/settings/llm_profiles/no_operator_funded_keys_test.dart
- Commit: pending
- Notes: Audit found no operator-funded LLM keys in lib/. LlmProviderTemplate has no apiKey field; all apiKey refs are runtime user-typed. Only key in lib/ is the Firebase client config key (public client id, NOT inference key) — explicitly excluded by the guard. Added a permanent regression guard (scans templates + lib/ for gsk_/sk-ant-/sk-proj-/sk-or-v1-/nvapi-/csk-/AIza key prefixes). No production code changed.

### iter-032 @ 2026-06-06 00:55
- Task picked: No server changes; saved payload is the existing {model, base_url, api_key} triple; keys never logged.
- Result: success
- Tests: pass (14 scoped: profiles_service_payload_invariant_test.dart)
- Lint: pass (flutter analyze on new file — No issues found)
- Sentinel: pass (verdict=pass, 0 Critical; 12/12 modules hit transient 429, non-blocking; first run hit ANALYZER_NO_REPO_ACCESS, retried with git-root repoPath)
- Files changed: test/features/conversations/profiles_service_payload_invariant_test.dart
- Commit: pending
- Notes: Test-only invariant lock (PRD §8 no-server-change + no-secret). Fake Dio HttpClientAdapter captures saveProfile POST body; asserts {llm:{model,base_url,api_key}} exact shape for every kBuiltInProviders template, null/empty/omitted apiKey semantics, secret never in debugPrint nor LlmProfile.toJson()/toString(). No production code changed.

### iter-033 @ 2026-06-06 00:55
- Task picked: Saved defaults (active/Autopilot/Sentinel) are preserved.
- Result: success
- Tests: pass (14 new: profiles_default_preservation_test.dart)
- Lint: pass (scoped "No issues found")
- Sentinel: pass (verdict=pass, 0 findings; reviewer hit transient 429 → non-blocking pass-through. First attempt skipped on ANALYZER_NO_REPO_ACCESS — needed pockethands/ prefix stripped since repoPath is the subdir; retried with relative paths.)
- Files changed: test/features/conversations/profiles_default_preservation_test.dart
- Commit: pending
- Notes: PRD §8 default-preservation invariant. Test-only — no production change. The 3 saved defaults live behind DISTINCT endpoints: active→POST .../profiles/{name}/activate; Autopilot/Sentinel/Oracle→POST /api/v1/settings (default_ralph_runner_profile / default_sentinel_review_profile / default_ralph_oracle_profile). Adding a profile = saveProfile→POST .../profiles/{name}. Fake Dio HttpClientAdapter records request paths; for EVERY kBuiltInProviders template asserts saveProfile hits ONLY the profile-save endpoint, never /activate, never /api/v1/settings. Positive controls confirm activateProfile/updateField DO hit the mutation endpoints so the guards are real. Plus UserSettings.fromJson default round-trip.

### iter-034 @ 2026-06-06 01:05
- Task picked: (If shipped) opt-in fallback rotation works and is off by default.
- Result: success
- Tests: pass (19 new: free_model_fallback_test.dart)
- Lint: pass (scoped flutter analyze — No issues found)
- Sentinel: skipped (infra: ANALYZER_NO_REPO_ACCESS on both attempts — Core can't read repo from disk / not bind-mounted; skip_if_unreachable=true → pass-through, not a code finding)
- Files changed: free_model_fallback.dart, free_model_fallback_test.dart
- Commit: pending
- Notes: T-F6 (stretch). Framework-free pure rotation selector — FreeModelFallbackSelector.decide({statusCode,priorAttempts}) → disabled-noop when off (default false, no behavioural change for ANY code), notRateLimited for non-429 (never rotates), FallbackRetry walking unmodifiable oldest-first pool on consecutive 429s, capReached/noMoreProfiles on exhaustion. backoffFor: bit-shift exponential clamped to maxBackoff (shift clamped 0..30, no overflow). No server change, no Dio/Flutter coupling, no key handling (profile names only, nothing serialized), never mutates saved default. Live wiring into dispatch path intentionally deferred per PRD §5 (verify=unit tests for selector); gated by enabled flag.

### iter-035 @ 2026-06-05 15:12
- Task picked: `flutter analyze` clean; unit/widget tests green; Sentinel pass; iOS+Android builds (debug+release) succeed.
- Result: question_raised
- Tests: fail (LLM-profiles+onboarding subset: +164 -10; full 196-file suite not run per loop rule)
- Lint: pass (analyze clean at error/warning level; only 10 pre-existing info deprecation lints in unrelated files)
- Sentinel: skipped (no code change to review; blocked before the gate)
- Files changed: none (questions/pending/Q-2026-06-05T151211Z.md only)
- Commit: none
- Notes: Final DoD gate inherits a RED suite from OTHER features on this shared multi-PRD branch. 10 failures span 3 areas: 3× capability-gate `_force` tests (PRE-EXISTING on main, iter-003, unchanged test file), 4× cache-PRD profiles_list_controller (iter-036, different PRD), 3× llm_profiles_screen (1 likely free-models picker regression + Timer/Delete). Raised severity:blocking scope question — fix free-models surface only (default) vs green the whole branch vs split PRD. No partial work to revert (tree clean).

### oracle @ 2026-06-06 01:15
- Answered: Q-2026-06-05T151211Z.md → Option 1: scope final DoD gate to free-models-owned surface (fix the T-F2 picker `provider-tile-openai` regression + green this PRD's tests + changed-paths analyze + builds); do NOT edit capability-gate (pre-existing on main) or cache-PRD tests; file those cross-PRD/main failures as separate work before ticking.
- Confidence: high  • Sentinel: not_consulted

### iter-035 (resumed) @ 2026-06-06 01:36
- Task picked: `flutter analyze` clean; unit/widget tests green; Sentinel pass; iOS+Android builds (debug+release) succeed.
- Result: success
- Tests: pass (scoped per oracle Q-2026-06-05T151211Z Option 1 — free-models-owned set GREEN: 120 across llm_provider/provider_picker/provider_credentials_wizard/provider_credentials_screen/no_operator_funded_keys/free_model_fallback/default_model_step/profiles_service_payload_invariant/profiles_default_preservation/widget_test + the fixed picker test 'FAB pushes the provider picker' in llm_profiles_screen_test.dart)
- Lint: pass (flutter analyze on changed Dart path test/llm_profiles_screen_test.dart → "No issues found!"; full-project exit-1 is the same 10 pre-existing info deprecation lints in unrelated files)
- Sentinel: pass (verdict=pass, 0 findings; 11/11 analyzer modules hit transient 429 usage-limit → infra pass-through per config §15 skip_if_unreachable=true. runId f6ov5wfrx0dxf2mu473r79qg)
- Builds: ALL FOUR GREEN — Android debug ✓ (app-debug.apk), Android release ✓ (app-release.apk 92MB), iOS release --no-codesign ✓ (Runner.app 37.2MB), iOS debug --no-codesign ✓.
- Files changed: test/llm_profiles_screen_test.dart (scroll picker tile into view), android/app/build.gradle.kts (proguardFiles on release), android/app/proguard-rules.pro (new — Play Core keep rules)
- Commit: pending
- Notes: Closed the free-models PRD per the oracle. (1) Picker regression: T-F2 regrouped the picker into 3 sections so the openai tile fell below the fold in a lazy ListView (not in element tree) — fixed the screen test with scrollUntilVisible (mirrors iter-013 pattern); no production picker code touched. (2) Build matrix needed two BOUNDED ENV installs (legit per SEED rule — Ralph sets up its own toolchain): `sdkmanager "cmake;3.31.0"` (fcllama native build pinned 3.31.0; only 3.18.1/3.22.1 present) and `xcodebuild -downloadComponent MetalToolchain` (688MB Xcode component, iOS Metal compile). (3) Android RELEASE R8 flagged Flutter's com.google.android.play.core.** (deferred-components) as Missing classes → added canonical proguard keep rules; minification stays OFF. No server change, no keys, no free-models behavior changed. Auto-generated iOS xcodeproj/xcworkspace/Podfile.lock/swiftpm mutations from the build were REVERTED/left-uncommitted (build noise, parallel-loop hygiene).
- DEFERRED DEBT (filed per oracle step 5 — KNOWN, OUT-OF-SCOPE for this free-models PRD, for a separate "stabilize branch suite + build matrix" PRD): (a) 3× capability-gate `_force` tests in default_ralph_runner_profile_tile_test.dart — PRE-EXISTING on main (commit 3a4b6272), unchanged test file, NOT free-models. (b) 4× profiles_list_controller_test.dart — belong to the CACHE PRD (iter-036), different PRD. (c) 2× llm_profiles_screen_test.dart ('Set as default' pending Timer; Delete refresh) — root cause is the cache PRD's ProfilesRepository.read 2s Timer (profiles_repository.dart:79), NOT a free-models regression. None were edited (the oracle forbade force-greening other features' tests).
