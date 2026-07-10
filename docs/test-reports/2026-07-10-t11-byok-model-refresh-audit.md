# T11 — BYOK & Model-Refresh Audit (2026-07-10)

Status: **IN PROGRESS** (Homer iter-027). This report is the T11 deliverable.
Scope: code-review audit (no private keys required) of provider templates,
base URLs, `/v1/models` parsing, credential validation, key secrecy, model
selection/persistence, stale-model handling, HTTP error mapping, and the
"Refresh models" action.

Key files under review:
- `pockethands/lib/features/settings/llm_profiles/llm_provider.dart` — provider enum + templates + base URLs + discovery-adapter routing.
- `pockethands/lib/features/settings/llm_profiles/model_discovery_service.dart` — `/v1/models` probing + parsing + HTTP status → typed result mapping.
- `pockethands/lib/features/settings/llm_profiles/provider_credentials_screen.dart` — BYOK entry, Connect, discovery branch, manual fallback.
- `pockethands/lib/features/settings/llm_profiles/provider_select_models_screen.dart` — multi-select model list.
- `pockethands/lib/features/settings/llm_profiles/llm_profiles_screen.dart` — profile list + edit/create screen.

---

## A. Base-URL / template correctness (per provider)

| Provider | Discovery adapter | Base URL / host used | `/v1/models` shape | Verdict |
|---|---|---|---|---|
| Anthropic | `_discoverAnthropic` | fixed `https://api.anthropic.com/v1/models`, `x-api-key` + `anthropic-version: 2023-06-01` | `{data:[{id}]}` via `_parseOpenAiData` | TODO verify |
| OpenAI | `_discoverOpenAiCompatible` | user base, `Bearer` | `{data:[{id}]}` | TODO verify |
| Google | `_discoverGoogle` | fixed `generativelanguage.googleapis.com/v1beta/models?key=` | `{models:[{name}]}` prefix-strip | TODO verify (OpenAI-compat path is `/v1beta/openai/`) |
| OpenRouter | OpenAI-compat | user base (expect `https://openrouter.ai/api/v1`), `Bearer` | `{data:[{id}]}` | TODO verify |
| Groq | OpenAI-compat | user base (`https://api.groq.com/openai/v1`), `Bearer` | `{data:[{id}]}` | TODO verify |
| Cerebras | OpenAI-compat | user base (`https://api.cerebras.ai/v1`), `Bearer` | `{data:[{id}]}` | TODO verify |
| NVIDIA NIM | OpenAI-compat | user base (`https://integrate.api.nvidia.com/v1`), `Bearer` | `{data:[{id}]}` | TODO verify |
| OpenCode Zen | OpenAI-compat | user base, `Bearer` | `{data:[{id}]}` | TODO verify |
| other-compatible | OpenAI-compat | user base, `Bearer` | `{data:[{id}]}` | OK by design |

NOTE: `llm_provider.dart` carries per-provider `defaultBaseUrl` / key-help
URLs. Confirm each row above against the enum's actual template constants
(read the `defaultBaseUrl`/`baseUrlHint` getters) and current vendor docs.

## B. Credential validation & key secrecy — FINDINGS (verified in code)

- ✅ Discovery uses a PLAIN `Dio` (no auth interceptor) so the OpenHands JWT
  is never attached to third-party hosts (`modelDiscoveryServiceProvider`).
- ✅ `_humanizeNetwork` never echoes `DioException.message` (which for Google
  holds the key in the URL query) — canned strings only.
- ✅ Google adapter's key-in-query URL is never logged.
- TODO: confirm `provider_credentials_screen.dart` masks the API-key field and
  that no `developer.log`/`print` echoes the key on any branch.

## C. HTTP error mapping — FINDINGS (verified in `_get`)

- ✅ 401/403 → `ModelDiscoveryUnauthorized` (form stays, no manual fallback).
- ✅ ≥500 → `ModelDiscoveryError` "server error, try again".
- ✅ other non-2xx (incl. 404) → `ModelDiscoveryUnsupported` (manual fallback).
- ✅ **429 (rate limit) — FIXED (this iter).** Added `ModelDiscoveryRateLimited`
  in `model_discovery_service.dart` (`_get` now special-cases `code == 429`
  before the `>= 500` branch) with message "You're being rate-limited (HTTP
  429). Wait a moment and try again, or type a model id manually below."
  Wired into both exhaustive switches in `provider_credentials_screen.dart`
  (Connect-flow error banner + quiet-retry manual-fallback path). Regression
  test: `model_discovery_service_test.dart` — "429 → ModelDiscoveryRateLimited
  with a useful message".

## D. Model selection / persistence / stale handling

- Multi-select on `provider_select_models_screen.dart`; edit screen persists
  `model` via `POST /settings/profiles/{name}`.
- TODO: verify that a previously-selected model that no longer appears in a
  fresh discovery is flagged as removed/stale rather than silently dropped.

## E. "Refresh models" action — **CORE ADDED (iter-028), UI wiring still open**

`grep -rn "Refresh models|refreshModels|refresh_models"` previously returned
**nothing**. iter-028 added
`lib/features/settings/llm_profiles/refresh_models_service.dart`:

- `RefreshModelsDiff.compute({previouslySelected, liveModels})` — a PURE
  (no I/O, no keys) reconciliation returning `{preserved, removed, added,
  live}`. Still-valid selections are preserved; ids no longer in the live
  list are flagged in `removed` (never silently dropped); new live ids
  land in `added`.
- `RefreshModelsService.refresh({provider, baseUrl, apiKey,
  previouslySelected})` — runs `ModelDiscoveryService.discover` and maps
  all 5 sealed `ModelDiscoveryResult` variants (`Ok` / `Unauthorized` /
  `Unsupported` / `RateLimited` / `Error`) to `RefreshModelsSuccess` (a
  diff) or `RefreshModelsFailure` (a key-free message). On ANY failure
  the caller's existing selections are left untouched — a refresh never
  clears a selection just because the endpoint was briefly unreachable.
- `test/features/settings/llm_profiles/refresh_models_service_test.dart`
  — 8 tests: 4 pure-diff cases (all preserved / one removed / empty
  selection / empty live list) + 4 end-to-end cases through a fake `Dio`
  transport (success diff, 401, 429, network timeout), including an
  explicit assertion that the API key string never appears in a failure
  message. `flutter analyze` clean, all 8 tests pass.

**Still open before T11 can be marked done:** wire an actual "Refresh
models" button into `provider_select_models_screen.dart` (or the profile
edit screen) that calls `RefreshModelsService.refresh` and renders the
diff (a removed-models banner + updated multi-select), and complete the
Section A per-provider template verdicts (still TODO) plus the Section C
key-secrecy TODO.

---

## Remaining work (next iters)
1. Fill in section A verdicts by reading each `LlmProvider` template constant.
2. Wire the new `RefreshModelsService` into a real "Refresh models" UI button
   (provider_select_models_screen.dart or the edit-profile flow) with a
   removed-models banner; add a widget test.
3. Verify the section C key-secrecy TODO (does `provider_credentials_screen.dart`
   mask the API-key field / never log it).
4. Run `flutter analyze` + the `test/features/settings/llm_profiles/` tests,
   then check the T11 tracker box.
