# POCKETHANDS — LLM Profiles overhaul (BYOK + Anthropic Console OAuth + model auto-discovery)

> **Status**: drafted 2026-05-27 by Claude/Cursor after live recon + web research.
> **Predecessor PRDs**:
>   - `POCKETHANDS_NAV_OVERHAUL.md` (active on Ralph) — moves the LLM Profiles entry point into the Settings hub. **HARD dependency** — this PRD edits `app.dart` route registrations and the LLM Profiles screen heavily; merging while NAV_OVERHAUL is active = conflict-tar pit.
>   - `POCKETHANDS_MCP_PRIVACY_AND_ISOLATION.md` (queued) — orthogonal; no touch points.
>   - `POCKETHANDS_FIRST_RUN_AND_DISCOVERY.md` (queued) — overlaps in onboarding: PRD §6 mentions the `DefaultModelStep` is currently a no-op card; this PRD optionally expands that step (see Phase G below). Coordinate ordering: this PRD should run AFTER FIRST_RUN_AND_DISCOVERY lands its boot-time JWT validation so we're not edit-warring over `auth_controller.dart`.
>   - `POCKETHANDS_REMOVE_COMMUNITY_AND_RECOMMENDED.md` (queued) — touches `app.dart` route registrations. Sequence after this PRD so the dust settles on LLM routes first; conflicts are mechanical.
>
> **Scope**: revamp the LLM Profiles experience around three user-direction asks:
>   1. **First-class BYOK** — explicit, well-supported flows for Anthropic / Google Gemini / OpenAI / OpenAI-compatible (OpenRouter, Groq, DeepSeek, local LM Studio / Ollama). Today everything funnels through one generic `{name, model, base_url, api_key}` triple with no per-provider hinting; this PRD adds provider templates and provider-aware copy.
>   2. **Anthropic Console OAuth** — a "Sign in with Anthropic" button that uses Anthropic's Console OAuth + PKCE flow (`https://platform.claude.com/oauth/authorize`, scope `org:create_api_key`) to programmatically mint a temporary API key on the user's Console account. **NOT the Claude subscription OAuth** — that's banned by Anthropic's ToS as of Feb 2026 and gets a 403 server-side already. Console OAuth is the legitimate equivalent UX.
>   3. **Auto-detect models** — when the user enters a Base URL + API Key (or completes Console OAuth), the app probes the provider's models endpoint (OpenAI-compatible: `GET <baseUrl>/v1/models`; Anthropic native: `GET https://api.anthropic.com/v1/models`; Google: `GET https://generativelanguage.googleapis.com/v1beta/models`), parses the list, and lets the user multi-select from it. Each selected model creates a profile. Manual "Model ID" text field is preserved as a graceful fallback when discovery fails.
>
> **NOT in scope**:
>   - **Claude.ai subscription OAuth** — explicitly banned (see §0.1). Any attempt would also 403 server-side.
>   - **Real-time chat with a profile-switcher mid-conversation** — already exists today (`ModelBadge` bottom sheet); this PRD doesn't touch it.
>   - **Per-conversation profile assignment at chat-start time** — out of scope. The server still uses `active_profile` as the default; per-conversation override stays the `switch_profile` mid-conversation mechanism.
>   - **Server-side LiteLLM dispatch changes** — none needed; provider routing is purely model-string-prefix-based in upstream OpenHands, which this PRD preserves.
>   - **Multi-account-per-provider** (e.g. two Anthropic Console accounts on one PocketHands user) — out of scope. v1 supports one Console OAuth bond per user; second login replaces.
>
> **Test plan budget**: ≤12 small commits (~150 lines each) so Ralph fits the whole thing in one session.

---

## §0 — Background & critical context

### §0.1 — Why we're NOT doing Claude subscription OAuth

User's ask included *"add anthropic oauth thirdparty login so we can use the anthropic subscription with our pockethands too"*. Web research surfaced a hard wall:

- **2026-01-09**: Anthropic deployed server-side enforcement on `api.anthropic.com` that rejects subscription-OAuth tokens from any client whose `User-Agent` / client metadata doesn't match the four official surfaces (Claude.ai web, Claude Desktop, Claude Code CLI, Claude Cowork). Third-party clients started getting `403 Forbidden` with body `{"error": "Subscription OAuth tokens are restricted to official Claude clients."}`.
- **2026-02-19**: Consumer ToS updated: *"Use of OAuth tokens obtained via Claude Free, Pro, or Max accounts in any other product, tool, or service is not permitted."* The ban was triggered by tools like OpenClaw routing $5k/mo of inference through $200/mo Max subscriptions.
- **2026-04-04**: Formal enforcement; the policy now states explicitly: *"Developers building products or services that call Claude on behalf of their users must use API key authentication from the Anthropic Console, or route through a supported cloud provider such as AWS Bedrock or Google Vertex AI."*

**Implication for PocketHands**: shipping subscription-OAuth would (a) fail at runtime (403), (b) be a ToS violation exposing PocketHands operators to legal risk, and (c) put end-user Claude accounts at risk of suspension. **We do NOT ship that path.**

**Legitimate alternative we DO ship**: Anthropic *Console* OAuth — same PKCE shape, different endpoints, scope `org:create_api_key`. The user clicks "Sign in with Anthropic", browser opens `https://platform.claude.com/oauth/authorize?...`, user logs into their *Console* account (pay-as-you-go billing, not subscription), PocketHands gets an OAuth token, **immediately exchanges it for a brand-new long-lived API key via `POST /v1/api_keys`**, stores the key (NOT the OAuth token) in the user's profile, and discards the OAuth token. From then on the profile behaves exactly like a paste-your-key flow — there's no ongoing OAuth refresh, just an API key.

This gives the user the "sign in with Anthropic" UX they wanted, uses their existing Anthropic identity, and respects the ToS. They still pay per-token like any Console user — but at least they don't have to manually go to console.anthropic.com → API Keys → "Create Key" and copy-paste.

### §0.2 — Why we ARE doing `/v1/models` auto-discovery (with provider-aware fallback)

Today the Model field is freeform text (`llm_profiles_screen.dart:723-737`). Users have to know the exact LiteLLM-style model id (e.g. `openai/cp/claude-opus-4-7`) — which they typically don't. The /v1/models pattern is industry-standard for OpenAI-compatible providers (Ollama, LM Studio, OpenRouter, vLLM, LocalAI, etc. all expose it) and major providers expose native equivalents.

**Discovery matrix** (verified via web research 2026-05-27):

| Provider | Endpoint | Auth | Response shape |
|---|---|---|---|
| OpenAI | `GET https://api.openai.com/v1/models` | `Authorization: Bearer <key>` | `{ "data": [{"id": "gpt-5", ...}, ...] }` |
| Anthropic (Console) | `GET https://api.anthropic.com/v1/models` | `x-api-key: <key>`, `anthropic-version: 2023-06-01` | `{ "data": [{"id": "claude-opus-4-7", ...}, ...] }` |
| Google Gemini | `GET https://generativelanguage.googleapis.com/v1beta/models?key=<key>` | query param | `{ "models": [{"name": "models/gemini-3-pro", ...}, ...] }` |
| OpenRouter | `GET https://openrouter.ai/api/v1/models` | `Authorization: Bearer <key>` | OpenAI-compatible |
| Groq | `GET https://api.groq.com/openai/v1/models` | `Authorization: Bearer <key>` | OpenAI-compatible |
| DeepSeek | `GET https://api.deepseek.com/v1/models` | `Authorization: Bearer <key>` | OpenAI-compatible |
| LM Studio | `GET http://localhost:1234/v1/models` | none (or stub) | OpenAI-compatible |
| Ollama | `GET http://localhost:11434/v1/models` | none | OpenAI-compatible |
| Anything else | unknown | unknown | unknown |

**Fallback strategy** (user direction 2026-05-27, option A — graceful degradation):

1. App auto-detects the provider from the base URL (string match: `api.anthropic.com` → Anthropic adapter; `generativelanguage.googleapis.com` → Google adapter; `*` → OpenAI-compatible adapter trying `<baseUrl>/v1/models`).
2. If discovery returns ≥1 model → multi-select UI; each selection creates one profile.
3. If discovery returns 0 models OR fails (network error, 401, malformed body) → fall back to the existing manual "Model ID" text field with a helpful error explaining what we tried. **User is NEVER blocked.**

### §0.3 — Why we're hiding (not removing) the Name field

User direction 2026-05-27: *"remove the Model name option from the new profile page. Simply Base URL and API Key (Optional) is fine. so remove name too."*

The server-side contract uses `name` as the URL path segment for `POST /api/v1/settings/profiles/{name}` and as the body param for `switch_profile` (`SwitchProfileRequest.profile_name`). The route handlers live in upstream OpenHands, NOT in our overlay (verified via grep across `.pockethands-patches/v0/`). Per `AGENTS.md` rule 1, we don't edit upstream Python on the Mac. So we cannot literally remove the name concept without an upstream-OpenHands patch.

**Compromise that honors the user's intent**: hide the Name field from the create form. Auto-derive from selected model id (already implemented at `llm_profiles_screen.dart:608-613,669-677`). For multi-model selection (one profile per chosen model), the names are auto-derived from each model id individually, with `-2`, `-3` suffixes on collision. In edit mode, the name displays as a non-editable badge (it's the URL key, can't change without a rename endpoint, which PRD §4.1 explicitly defers).

If a future PRD wants to actually remove name from the server, it can add a `POST /settings/profiles` endpoint (no `{name}` path) that auto-generates the identifier server-side. Out of scope for this PRD.

### §0.4 — Why this PRD does NOT change the `kDefaultProfileBaseUrl` cleanup

`kDefaultProfileBaseUrl` (`llm_profiles_screen.dart:45`) is dead code after the 2026-05-27 fix. It's also right in the file we're heavily editing here. Phase A T-LP-1 deletes it as a one-line cleanup commit at the start.

---

## §1 — Acceptance criteria

- **AC-1**: The "Create new profile" entry point is replaced by a "**Add LLM provider**" flow with provider-aware templates. The user lands on a provider picker screen with first-class tiles for **Anthropic**, **Google Gemini**, **OpenAI**, **OpenRouter**, and an **"Other (OpenAI-compatible)"** generic option. Each tile has an icon and one-line description.
- **AC-2**: Tapping any provider tile other than Anthropic opens a streamlined form: **Base URL** (pre-filled with that provider's canonical URL but editable — Anthropic `https://api.anthropic.com`, OpenAI `https://api.openai.com/v1`, Google `https://generativelanguage.googleapis.com`, OpenRouter `https://openrouter.ai/api/v1`, Other = empty) + **API Key** (paste field, obscured, helper text linking to that provider's key-management page).
- **AC-3**: Tapping the **Anthropic** tile shows TWO sub-options: "**Sign in with Anthropic Console**" (OAuth PKCE → mints API key) and "**Paste API key**" (the regular BYOK path). User picks one.
- **AC-4**: After credentials are entered (paste or OAuth-completion), tapping **"Connect"** runs model discovery. On success, the screen shows a multi-select list of available models with a checkbox per row. Tapping **"Create profiles"** creates one profile per selected model (POST per profile, atomically). User can also tap a "Switch to manual model entry" link to fall back to a single freeform Model ID input.
- **AC-5**: When model discovery fails or returns 0 models, the UI surfaces an informative error ("Couldn't fetch models from this endpoint. The provider may not support /v1/models, or your credentials may be wrong. You can still type a model ID manually below.") and AUTOMATICALLY shows the manual Model ID text field. User never gets stuck on an unrecoverable error.
- **AC-6**: The "**Name**" field is hidden from the create form. Each created profile's name is auto-derived from the model id (`openai/cp/claude-opus-4-7` → `claude-opus-4-7`; collisions resolved with `-2`, `-3` suffixes via pre-flight GET `/settings/profiles`). In edit mode the name is displayed as a non-editable `Chip` widget with a tooltip explaining "Name is auto-managed; create a new profile to change it." The existing slash-rejection validator is dropped because the user can no longer type a slash.
- **AC-7**: Existing profiles (created before this PRD shipped) continue to render and edit correctly. The list screen (`LlmProfilesListScreen`) is unchanged in behavior; only the create flow is restructured. Edit form keeps the Model field editable (so users can fix a typo'd model id on an old profile) but locks the Name field.
- **AC-8**: Anthropic Console OAuth flow:
  - Opens `https://platform.claude.com/oauth/authorize?client_id=<OUR_REGISTERED_CLIENT_ID>&response_type=code&redirect_uri=oh://anthropic-oauth/callback&scope=org%3Acreate_api_key&code_challenge=<S256>&code_challenge_method=S256&state=<random>` inside `flutter_web_auth_2`.
  - On callback, exchanges code at `https://platform.claude.com/v1/oauth/token` for an OAuth access token (one-shot use — we don't store this).
  - Immediately calls `POST https://api.anthropic.com/v1/api_keys` with `Authorization: Bearer <oauth_token>` body `{"name": "PocketHands on <device-name>"}` to mint a fresh API key.
  - Persists the minted key as the profile's `api_key` via the existing `POST /settings/profiles/{name}` flow. Discards the OAuth token.
  - On any failure (user cancels, exchange fails, key minting fails), the form gracefully falls back to the paste-API-key path with an explanatory snackbar.
- **AC-9**: The `kRecommendedMcpsEnabled`-style feature flag `kAnthropicConsoleOauthEnabled` (Dart `const bool`, default `false`) gates the "Sign in with Anthropic Console" button. We DO NOT enable it until the human owner registers a real Anthropic Console OAuth client (see §3.5). Until then, the Anthropic tile shows only the "Paste API key" sub-option.
- **AC-10**: Tests:
  - Provider picker screen renders all 5 tiles.
  - Each provider's BYOK form pre-fills the correct base URL.
  - Model discovery service correctly hits OpenAI / Anthropic / Google endpoints (mocked).
  - Multi-select creates N profiles via N sequential POSTs.
  - Discovery-failure path surfaces the manual fallback.
  - Auto-name derivation produces unique names on collision.
  - Anthropic OAuth code-exchange is mocked end-to-end (we don't actually hit Anthropic in tests).
- **AC-11**: `flutter analyze` clean. All existing tests pass. Sentinel review pass.

---

## §2 — Tasks (numbered for Ralph's queue/journal)

### Phase A — Foundations (2 commits)

**T-LP-1**: Cleanup pass on `llm_profiles_screen.dart`:
  - Delete the `kDefaultProfileBaseUrl` constant (lines 45–46) — verified dead via grep.
  - Delete any stale comments referencing it.
  - Run `flutter analyze` clean.
  - (1 commit, ≤30 lines)

**T-LP-2**: Create the new provider type model.
  - New file `pockethands/lib/features/settings/llm_profiles/llm_provider.dart`:
    ```dart
    enum LlmProvider {
      anthropic, openai, google, openrouter, otherCompatible;
      // ...
    }
    class LlmProviderTemplate {
      final LlmProvider provider;
      final String displayName;
      final String defaultBaseUrl;  // may be ''
      final String keyHelpUrl;
      final String iconAsset;       // or IconData; pick one
      final String description;
      const LlmProviderTemplate({...});
    }
    const List<LlmProviderTemplate> kBuiltInProviders = [ ... ];
    ```
  - Hardcoded list of 5 templates with verified base URLs (see AC-2 + §0.2 table).
  - Unit-test file `test/features/settings/llm_profiles/llm_provider_test.dart` — verify each template's URL parses, has non-empty fields.
  - (1 commit, ≤90 lines)

### Phase B — Model discovery service (2 commits)

**T-LP-3**: New service `pockethands/lib/features/settings/llm_profiles/model_discovery_service.dart`:
  - Single entry point: `Future<ModelDiscoveryResult> discover({required LlmProvider provider, required String baseUrl, required String apiKey, CancelToken? cancelToken});`
  - Per-provider adapter dispatch:
    - `openai` / `openrouter` / `otherCompatible`: `GET <baseUrl trim trailing />/v1/models` with `Authorization: Bearer <key>`. Some endpoints already have `/v1` in the base URL — handle the double-`/v1` case by detecting trailing `/v1` and not appending. Tests cover both shapes.
    - `anthropic`: `GET https://api.anthropic.com/v1/models` with headers `x-api-key: <key>`, `anthropic-version: 2023-06-01`. Override `baseUrl` to the canonical Anthropic host even if user typed something else (with a warn-log).
    - `google`: `GET https://generativelanguage.googleapis.com/v1beta/models?key=<key>` — API key in query string (Google's convention). NEVER log this URL.
  - Tight timeout: connect 5s, receive 8s (don't make the user wait forever).
  - Result type:
    ```dart
    sealed class ModelDiscoveryResult { }
    class ModelDiscoveryOk extends ModelDiscoveryResult {
      final List<DiscoveredModel> models;   // [{id, displayName?, contextWindow?}, ...]
    }
    class ModelDiscoveryUnauthorized extends ModelDiscoveryResult { final String? message; }
    class ModelDiscoveryUnsupported extends ModelDiscoveryResult { final String? message; }  // 404, malformed body, empty list
    class ModelDiscoveryError extends ModelDiscoveryResult { final String message; }       // network, timeout, etc.
    ```
  - All error branches MUST include a human-readable message tailored to the failure mode. (See `linked_providers_service.dart` for the pattern.)
  - (1 commit, ≤140 lines)

**T-LP-4**: Unit tests for `model_discovery_service.dart` covering:
  - OpenAI happy path: 200 + `{"data": [{"id": "gpt-5"}, ...]}` → ModelDiscoveryOk with 1+ entries.
  - Anthropic happy path: 200 + `{"data": [{"id": "claude-opus-4-7"}, ...]}` parsed correctly via x-api-key adapter.
  - Google happy path: 200 + `{"models": [{"name": "models/gemini-3-pro"}, ...]}` → strips `models/` prefix, returns plain ids.
  - Double-/v1 base URL: `https://api.openai.com/v1` → still works, doesn't produce `/v1/v1/models`.
  - 401: returns ModelDiscoveryUnauthorized.
  - 404 / malformed body: returns ModelDiscoveryUnsupported.
  - Timeout / network error: returns ModelDiscoveryError with a useful message.
  - **API key NEVER appears in error messages** (regression test — we don't leak credentials in logs).
  - File: `test/features/settings/llm_profiles/model_discovery_service_test.dart`.
  - (1 commit, ≤140 lines)

### Phase C — Provider picker screen (2 commits)

**T-LP-5**: New screen `pockethands/lib/features/settings/llm_profiles/provider_picker_screen.dart`:
  - Route `/settings/profiles/new` (replaces the old "tap FAB → editor" flow).
  - `AppBar.title`: "Add LLM provider".
  - Body: vertical list of 5 `ListTile` widgets, one per `kBuiltInProviders` entry, each with:
    - Leading: provider icon.
    - Title: provider display name (e.g. "Anthropic").
    - Subtitle: one-line description (e.g. "Claude models — Console API key").
    - Trailing: `Icons.chevron_right`.
  - Tapping a tile pushes the credentials form screen (`/settings/profiles/new/{provider_id}`) with the provider passed as a typed argument.
  - For the Anthropic tile, the form screen presents the two sub-options (OAuth or paste). For others, it goes straight to the BYOK form.
  - Widget tests for the picker render + tap dispatch.
  - (1 commit, ≤130 lines)

**T-LP-6**: Update `llm_profiles_screen.dart` (the list screen) so that the **FAB** now pushes the provider picker instead of opening the editor dialog directly:
  - `onPressed` of the FAB → `context.pushNamed(ProviderPickerScreen.routeName)`.
  - The existing `_McpEditorPage`-style modal editor stays for EDIT mode only (tapping an existing row's edit button).
  - Update the empty-state CTA to say "Connect your first LLM provider" instead of "Create profile", with a primary button that also pushes the picker.
  - Register the new route in `app.dart`.
  - Widget test: tap FAB → assert picker is pushed.
  - (1 commit, ≤90 lines)

### Phase D — BYOK credentials form + discovery + multi-select (2 commits)

**T-LP-7**: New screen `pockethands/lib/features/settings/llm_profiles/provider_credentials_screen.dart`:
  - Route `/settings/profiles/new/byok/{providerId}` (path param is the enum name, e.g. `anthropic` / `openai` / `google` / `openrouter` / `other_compatible`).
  - `AppBar.title`: dynamic — "Add Anthropic key" / "Add OpenAI key" / etc.
  - Form fields (in this exact order):
    1. **Base URL** — `TextFormField` pre-filled from `template.defaultBaseUrl`, editable. Hidden entirely for Anthropic and Google because their endpoints are fixed (the discovery service hardcodes them anyway). Helper text per provider.
    2. **API Key** — `TextFormField` obscured by default with a show/hide toggle. Helper text links to the provider's key-management page (`template.keyHelpUrl`).
  - Primary action button: "**Connect**" — disabled until both fields valid (or only API key for Anthropic/Google). On tap:
    1. Show loading spinner; disable form.
    2. Call `modelDiscoveryServiceProvider.discover(...)`.
    3. Branch:
       - `Ok(models)`: push the multi-select model-list screen (T-LP-8), passing `(provider, baseUrl, apiKey, models)`.
       - `Unauthorized`: snackbar "API key rejected. Check that you pasted it correctly." Keep the form, don't push anywhere.
       - `Unsupported` / 0 models / `Error`: AUTO-fall-back: replace the form body with a manual entry field + a "We couldn't auto-detect models from this endpoint. Type the model id manually:" banner. The user types a model id, taps "Create profile", we save one profile and pop back to the list.
  - The fall-back behavior is critical (AC-5): users with weird endpoints (LiteLLM proxies, vLLM with auth off, etc.) must NEVER be blocked.
  - Widget tests for happy + fall-back paths.
  - (1 commit, ≤150 lines)

### Phase H — Verification + Sentinel review (1 commit)

**T-LP-14**: Smoke + Sentinel review (per Joseph's standing E2E policy — Ralph: NO emulator install + walkthrough):
  - `flutter analyze` clean (no warnings about dead constants, unused imports, etc.).
  - `flutter test` — all existing tests pass + new ones added in T-LP-2, T-LP-4, T-LP-5, T-LP-7, T-LP-8, T-LP-9, T-LP-11, T-LP-12 cover their respective ACs.
  - `flutter build apk` succeeds (build-only — do NOT install on emulator).
  - **Write `docs/test-reports/<date>-llm-profiles-joseph-e2e-script.md`** — a checklist Joseph will run after Ralph ships, with the 6 steps below transcribed for him to execute manually on his emulator:
    1. Settings → "My LLM profiles" (or whatever NAV_OVERHAUL renamed it to) → tap FAB → land on Provider Picker.
    2. Tap OpenAI → form has Base URL pre-filled to `https://api.openai.com/v1` and an empty API Key field.
    3. Paste a real (test) OpenAI key → tap Connect → model list appears → multi-select 2 models → tap Create profiles → list now shows 2 new entries.
    4. Tap Anthropic → only "Paste API key" button visible (flag off by default per AC-9). Paste a real Anthropic key → discovery hits `api.anthropic.com/v1/models` with `x-api-key` header → list rendered → create profile.
    5. Tap "Other (OpenAI-compatible)" → leave base URL empty → tap Connect → fall-back UX renders "We couldn't auto-detect…" + manual Model ID input.
    6. Open an existing legacy profile → confirm Name field is locked Chip with tooltip; Model field editable.
  - Mark this checklist `[DEFERRED — Joseph runs E2E]` in the tracker. Ralph does NOT execute it.
  - Sentinel review on the consolidated diff with `agentSummary` describing what was added vs deferred.
  - (1 commit, ≤100 lines)

---

## §3 — Design notes for Ralph

### §3.1 — Why per-provider templates instead of one generic form?

Today's form forces users to know LiteLLM-style model prefixes (`openai/cp/...`, `anthropic/...`) AND the right base URL AND the API key location. The user-direction asks fundamentally change that: "you don't need to put in the model name anymore". The cleanest way to deliver that UX is provider templates: the user picks their provider FIRST, which determines (a) the canonical base URL, (b) the discovery endpoint shape, (c) the model-id-to-LiteLLM-prefix mapping, and (d) where to send them to find their key.

This adds a typed `LlmProvider` enum to the codebase — explicitly noted in the recon as "no existing multi-provider scaffolding" — but it's a Flutter-only enum, NOT plumbed into the server. The server still receives the same `{model, base_url, api_key}` triple it always did; we just construct those values smarter on the client.

### §3.2 — Why is `kAnthropicConsoleOauthEnabled` flag-gated?

Anthropic Console OAuth requires registering an OAuth client at `console.anthropic.com → Settings → OAuth Apps` (paid-tier feature). The human owner (Joseph) does that registration once and embeds the resulting `client_id` into `anthropic_oauth_service.dart`. Until that registration is done, the OAuth button is hidden. This is identical to the pattern we used for `kRecommendedMcpsEnabled` in the previous PRD.

The flag also acts as a kill-switch: if Anthropic ever further restricts Console OAuth (similar to the subscription-OAuth ban), flip the flag to `false` and the affected feature disappears in the next release without removing code.

### §3.3 — Why don't we cache the OAuth token / refresh it?

The minted API key IS the long-lived credential — it doesn't expire on a refresh schedule (Anthropic Console keys are revocation-only). The OAuth token is one-shot, used immediately to mint the key, then discarded. This keeps PocketHands stateless w.r.t. Anthropic auth (no refresh-token storage, no token-expiry handling). Trade-off: if the user revokes the API key from console.anthropic.com, the profile breaks and they have to re-OAuth. That's acceptable for v1 — the alternative (storing refresh tokens) adds significant complexity.

### §3.4 — Why does the "Other (OpenAI-compatible)" path skip provider-prefix canonicalization?

LiteLLM dispatch on the server uses the model string prefix. For `openai/...`, `anthropic/...`, `gemini/...` it knows what to do. For weird endpoints (LiteLLM proxies, vLLM, custom gateways), the user typically knows what prefix to use — we should not silently rewrite their model id. So for the "Other" path, we pass the raw discovered id through unchanged. This is documented in helper text on the form: *"Model ids are passed unchanged to your endpoint. If your endpoint needs a `provider/` prefix, include it."*

### §3.5 — Anthropic Console OAuth client registration runbook (for the human owner)

Out-of-band setup the human owner does ONCE before flipping the flag:

1. Sign in at `https://console.anthropic.com` with the PocketHands operator's Console account.
2. Navigate to Settings → OAuth Apps (path may shift; current as of 2026-05).
3. Create a new OAuth app:
   - Name: "PocketHands"
   - Description: "Mobile client for self-hosted OpenHands"
   - Redirect URI: `oh://anthropic-oauth/callback`
   - Allowed scopes: `org:create_api_key`
4. Copy the issued `client_id`.
5. Paste it into `anthropic_oauth_service.dart` replacing the `TODO_REGISTER_WITH_ANTHROPIC` placeholder.
6. Flip `kAnthropicConsoleOauthEnabled = true` in `anthropic_oauth_flag.dart`.
7. Build + deploy a new Flutter release.
8. Smoke-test: cold-start the app on emulator, add Anthropic profile → tap "Sign in with Anthropic Console" → complete OAuth → confirm profile is created with a valid key.

The runbook is also embedded as a commented block at the top of `anthropic_oauth_service.dart` so a future maintainer doesn't have to dig through this PRD.

### §3.6 — Coordination with NAV_OVERHAUL (HARD dependency)

NAV_OVERHAUL touches:
  - `app.dart` route registrations (moves orphaned routes into the Settings hub).
  - The Home AppBar action row (which currently houses the LLM Profiles entry icon).
  - `llm_profiles_screen.dart` tile in the Settings hub.

This PRD touches:
  - `app.dart` (adds 4 new routes: `/settings/profiles/new`, `/settings/profiles/new/byok/{providerId}`, `/settings/profiles/new/select-models`, plus reserved namespace for OAuth callback handler).
  - `llm_profiles_screen.dart` (heavy edits — FAB behavior, edit dialog, name field lock).
  - `default_model_step.dart` if Phase G runs.

**Hard rule**: this PRD must NOT start until NAV_OVERHAUL completes. Ralph's queue ordering enforces this naturally — NAV_OVERHAUL is `active` and this PRD will be queued behind the 4 already-queued PRDs.

### §3.7 — Compatibility with REMOVE_COMMUNITY_AND_RECOMMENDED

That PRD adds `/settings/mcp/recommended` and renames `/settings/mcp` tile copy. **It does NOT touch any LLM-profile-related code or routes.** Zero overlap.

---

## §4 — Risks & rollback

### §4.1 — Risk: a provider's `/v1/models` returns thousands of entries (OpenRouter)

OpenRouter, for example, exposes ~200 models. UX risk: scrolling fatigue. Mitigation:
  - Multi-select screen has an `AppBar` search field (debounced) that filters the list client-side.
  - Initial scroll position is the top; user can quickly tap a few they recognize.
  - The "Select all" toggle is removed for lists > 50 entries (otherwise users accidentally create 200 profiles).

### §4.2 — Risk: Anthropic Console OAuth flow is silently broken (Anthropic changes endpoint)

Mitigation: the flag-gating means a broken OAuth flow is invisible to users (button hidden). If Anthropic announces breaking changes, flip the flag, ship a release, follow up at leisure. The paste-API-key path remains as the always-working alternative.

### §4.3 — Risk: a user accidentally creates 50 duplicate profiles

The auto-name collision suffix (`-2`, `-3`, …) prevents true duplicates but doesn't prevent the user from creating, say, 50 profiles for the same provider over time. Mitigation: the list screen sorts alphabetically; duplicate-prefix profiles cluster together visually so the user can clean them up. Out of scope for this PRD to add bulk-delete (defer to a follow-up).

### §4.4 — Rollback

Each phase is git-revert independent:
  - Phase A → restores the `kDefaultProfileBaseUrl` constant.
  - Phases B-D → reverts the new screens; existing edit dialog still works for create+edit (the FAB just points back at it).
  - Phase E → reverts OAuth code; users fall back to paste-API-key.
  - Phase F → restores the editable Name field (with the slash-rejection validator).
  - Phase G → restores the no-op `DefaultModelStep`.

---

## §5 — Open questions Ralph should NOT block on

1. **Should we surface the provider's display-name in the model list (e.g. "Claude Opus 4.7" instead of `claude-opus-4-7`)?** Default: just show the raw id for v1; pretty-naming is a follow-up that needs per-provider model→pretty-name maps.
2. **Should the "Sign in with Anthropic Console" button also exist on the OpenAI tile (for OpenAI's recently-launched OAuth)?** Default: NO. OpenAI's OAuth equivalent isn't well-documented; defer to a follow-up PRD if/when there's clear precedent.
3. **Should we add a "test connection" affordance on each profile row in the list?** Default: defer (already noted as a follow-up from the previous PRD `POCKETHANDS_REMOVE_COMMUNITY_AND_RECOMMENDED.md`).

If Ralph hits ambiguity not covered here, ask via the Mac oracle. Do not silently choose.

---

## §6 — Non-goals (explicit)

- **Claude.ai subscription OAuth** — banned by Anthropic ToS as of Feb 2026 (see §0.1). NEVER attempt.
- Server-side LLM-profile schema changes — none.
- Per-conversation profile selection at chat-start time — out of scope.
- Multi-account-per-provider (e.g. two Anthropic Console accounts on one PocketHands user) — out of scope.
- Pretty-naming of models (mapping `claude-opus-4-7` → "Claude Opus 4.7" for display) — follow-up.
- Bulk delete / cleanup of profiles list — follow-up.
- A "test connection" affordance on profile rows — follow-up.
- OpenAI OAuth (analogous to Anthropic Console OAuth) — defer until well-documented.
- Google Vertex AI auth (gcloud / service accounts) — Google is API-key only in this PRD.

---

## §7 — Definitions / glossary

- **BYOK** — Bring Your Own Key. The user has their own API key (from console.anthropic.com / platform.openai.com / aistudio.google.com / etc.) and pastes it into PocketHands. The key never leaves the user's OpenHands server.
- **Anthropic Console OAuth** — OAuth-PKCE flow against `platform.claude.com` that mints a fresh API key for a Console account. Legitimate and ToS-safe.
- **Anthropic subscription OAuth** — OAuth flow against `claude.ai` for a Pro/Max subscription. **Banned by Anthropic ToS for third-party tools.** NOT shipped.
- **`/v1/models` discovery** — Industry-standard endpoint on OpenAI-compatible providers that lists available models. Used here as the primary "auto-detect models" mechanism.
- **Manual fallback** — Plain text field for the model id, shown when `/v1/models` discovery fails or returns 0 results. Users on weird endpoints (LiteLLM proxies, vLLM with auth off, etc.) are never blocked.
- **`kAnthropicConsoleOauthEnabled`** — Dart `const bool` feature flag (default `false`). Flipped to `true` after the human owner registers an Anthropic Console OAuth client and pastes the `client_id` into the codebase.
- **`active_profile`** — Server-side per-user pointer naming the user's currently-active LLM profile. Set by `POST /settings/profiles/{name}/activate`. Read by upstream OpenHands at conversation-start time as the default model+key. Already exists; not changed by this PRD.

---

End of PRD. ~14 commits, all client-side. No server overlay changes. No upstream OpenHands edits.
