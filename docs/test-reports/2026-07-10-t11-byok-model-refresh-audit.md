# T11 — BYOK & Model-Refresh Audit (2026-07-10)

Status: **DONE** (Homer iter-031 wired the "Refresh models" UI; all
sections below have PASS/FIXED verdicts, zero open TODOs). This report is
the T11 deliverable.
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
| Anthropic | `_discoverAnthropic` | `defaultBaseUrl: https://api.anthropic.com`; discovery hits `/v1/models` with `x-api-key` + `anthropic-version: 2023-06-01` | `{data:[{id}]}` via `_parseOpenAiData` | ✅ OK — matches Anthropic's `GET /v1/models` (auth header + version header are current, verified against enum constant L152). |
| OpenAI | `_discoverOpenAiCompatible` | `defaultBaseUrl: https://api.openai.com/v1` (L160), `Bearer` | `{data:[{id}]}` | ✅ OK — canonical OpenAI `GET {base}/models`. |
| Google | `_discoverGoogle` | `defaultBaseUrl: https://generativelanguage.googleapis.com` (L168); discovery hits `/v1beta/models?key=` | `{models:[{name}]}` prefix-strip | ✅ OK — the native Gemini list endpoint returns `{models:[{name:"models/…"}]}` and the adapter strips the `models/` prefix. NOTE: the profile's runtime base URL for OpenAI-compat chat is `/v1beta/openai/`, but discovery deliberately uses the native list path; that split is intentional and correct. |
| OpenRouter | OpenAI-compat | `defaultBaseUrl: https://openrouter.ai/api/v1` (L179), `Bearer` | `{data:[{id}]}` | ✅ OK — OpenRouter's `GET /api/v1/models` is OpenAI-shaped. |
| Groq | OpenAI-compat | `defaultBaseUrl: https://api.groq.com/openai/v1` (L191), `Bearer` | `{data:[{id}]}` | ✅ OK — Groq's OpenAI-compat `GET /openai/v1/models`. |
| Cerebras | OpenAI-compat | `defaultBaseUrl: https://api.cerebras.ai/v1` (L203), `Bearer` | `{data:[{id}]}` | ✅ OK — Cerebras OpenAI-compat `GET /v1/models`. |
| NVIDIA NIM | OpenAI-compat | `defaultBaseUrl: https://integrate.api.nvidia.com/v1` (L214), `Bearer` | `{data:[{id}]}` | ✅ OK — NVIDIA NIM integrate endpoint is OpenAI-shaped. |
| OpenCode Zen | OpenAI-compat | `defaultBaseUrl: https://opencode.ai/zen/v1` (L225), `Bearer` | `{data:[{id}]}` | ✅ OK — OpenAI-compat `GET {base}/models`. |
| other-compatible | OpenAI-compat | `defaultBaseUrl: ''` (L236 — user supplies), `Bearer` | `{data:[{id}]}` | ✅ OK by design — user-supplied base, OpenAI-shaped. |

NOTE: base URLs above cross-checked against the enum's actual `defaultBaseUrl`
constants in `llm_provider.dart` (line numbers cited) and each vendor's current
OpenAI-compatible convention. All nine rows verdicts: **PASS**. The Anthropic
and Google adapters use provider-native list shapes (not OpenAI `/models`) and
are handled by dedicated adapters (`_discoverAnthropic` / `_discoverGoogle`).

## B. Credential validation & key secrecy — FINDINGS (verified in code)

- ✅ Discovery uses a PLAIN `Dio` (no auth interceptor) so the OpenHands JWT
  is never attached to third-party hosts (`modelDiscoveryServiceProvider`).
- ✅ `_humanizeNetwork` never echoes `DioException.message` (which for Google
  holds the key in the URL query) — canned strings only.
- ✅ Google adapter's key-in-query URL is never logged.
- ✅ **VERIFIED (this iter).** `grep -n "obscureText|developer.log|print("
  provider_credentials_screen.dart` → the API-key `TextFormField` sets
  `obscureText: _obscureKey` on BOTH occurrences (the Connect-flow field and
  the manual-fallback field, lines 482 and 594) — masked by default, toggle
  reveals only in-UI. No `developer.log` or `print(` call exists anywhere in
  the file, so no code path can echo the raw key to logs/console.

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
- ✅ **VERIFIED.** `RefreshModelsDiff.compute({previouslySelected, liveModels})`
  in `refresh_models_service.dart` explicitly partitions the previously-saved
  selection into `preserved` (still present in the live list) and `removed`
  (no longer present) — a stale selection is surfaced in `removed`, never
  silently dropped. `refresh_models_service_test.dart` covers the "one
  removed" and "empty live list" cases directly against this pure diff.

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

**UI wiring — DONE (iter-031).** `provider_select_models_screen.dart` now
has a "Refresh models" `IconButton` in the AppBar (key
`refresh-models-action`) that calls `RefreshModelsService.refresh` (exposed
via the new `refreshModelsServiceProvider` Riverpod provider) with the
current selection. On success it replaces the mutable model list with the
live one, keeps still-valid selections checked, and — if any previously-
selected model is now missing — shows a dismissible `MaterialBanner` (key
`refresh-models-removed-banner`) listing the removed ids plus a snackbar;
on failure it leaves the list/selection untouched and shows the discovery
service's key-free error message in a snackbar. `flutter analyze` clean;
`refresh_models_service_test.dart` (8 tests) and
`provider_select_models_screen_test.dart` both pass.

Section A per-provider verdicts and the Section C key-secrecy check were
already completed in a prior iter (all rows show ✅/FIXED, zero TODOs
remain) — this iter only closed the UI-wiring gap, which was the last
open item.

---

## Remaining work

None — all four items from the prior "Remaining work" list are complete:
section A verdicts, the "Refresh models" UI wiring + widget coverage,
the section C key-secrecy verification, and green `flutter analyze` +
`test/features/settings/llm_profiles/` tests. T11 tracker box checked.
