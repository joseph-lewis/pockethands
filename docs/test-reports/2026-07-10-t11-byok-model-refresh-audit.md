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

## E. "Refresh models" action — **GAP (primary T11 fix)**

`grep -rn "Refresh models|refreshModels|refresh_models"` returns **nothing**.
There is NO explicit "Refresh models" affordance that re-fetches the live
model list, preserves still-valid selections, and flags removed models.
T11 requires adding/verifying this. This is the main code change for T11.

---

## Remaining work (next iters)
1. Fill in section A verdicts by reading each `LlmProvider` template constant.
2. Add a 429 → `ModelDiscoveryRateLimited` (or a useful 429 message) mapping in
   `model_discovery_service.dart` `_get`, with a regression test.
3. Add the "Refresh models" action (re-run discovery, diff against saved
   selections, flag removed models, never log the key) + tests.
4. Run `flutter analyze` + the `test/features/settings/llm_profiles/` tests.
