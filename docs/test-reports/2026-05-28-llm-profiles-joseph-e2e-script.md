# LLM Profiles overhaul (BYOK + Console OAuth + model auto-discovery) — Joseph E2E script

> **Status: `[DEFERRED — Joseph runs E2E]`** — per the standing E2E policy, Ralph does
> NOT install the APK on an emulator, drive ADB taps, sign into provider OAuth, or paste
> real provider API keys. This is the manual walkthrough Joseph runs **after** the Flutter PR
> for `POCKETHANDS_LLM_PROFILES` merges.
>
> **PRD:** `.ralph/prd.md` (POCKETHANDS — LLM Profiles overhaul)
> **Branch:** `ralph/20260528-044539` (T-LP-1 … T-LP-14)
> **Build verified by Ralph (this PRD's scope):**
> - `flutter analyze` clean on all touched lib files (`No issues found!`).
> - `flutter test` green on all 8 touched test files (**80 tests passed**):
>   `llm_profiles_screen_test.dart`, `llm_provider_test.dart`,
>   `model_discovery_service_test.dart`, `provider_picker_screen_test.dart`,
>   `provider_credentials_screen_test.dart`, `provider_select_models_screen_test.dart`,
>   `anthropic_oauth_service_test.dart`, `default_model_step_test.dart`.
> - `flutter build apk --debug` — build-only (NOT installed; see build log
>   `.ralph/iterations/iter-015/build-apk.log`).

---

## Preconditions

- A debug or release build of the `ralph/20260528-044539` branch installed on a device/emulator.
- A **test** OpenAI API key, a **test** Anthropic Console API key, and (optionally) an
  OpenAI-compatible endpoint without a `/v1/models` route (e.g. a bare LiteLLM proxy) to exercise
  the manual fall-back. Use throwaway keys — these get persisted into a profile on the server.
- `kAnthropicConsoleOauthEnabled` is still `false` (default — see
  `pockethands/lib/features/settings/llm_profiles/anthropic_oauth_flag.dart`). Do NOT flip it for
  this run; step 4 verifies the flag-off behaviour ("Paste API key" only, no OAuth button). The
  OAuth path itself cannot be exercised until the human owner completes the §3.5 client
  registration runbook (embedded at the top of `anthropic_oauth_service.dart`).

---

## Checklist

### 1. Entry point — FAB → Provider Picker (AC-1)

Open **Settings → "My LLM profiles"** (or whatever NAV_OVERHAUL renamed the tile to).

- [ ] Tap the **FAB** → land on the **"Add LLM provider"** picker screen (AppBar title reads
      "Add LLM provider").
- [ ] The picker shows **5 tiles** — Anthropic, Google Gemini, OpenAI, OpenRouter, and
      "Other (OpenAI-compatible)" — each with an icon, a one-line description, and a chevron.
- [ ] (Empty-state regression) With **no** profiles yet, the list-screen empty state shows
      **"Connect your first LLM provider"** and tapping it also lands on the picker.

### 2. OpenAI BYOK form pre-fill (AC-2)

- [ ] Tap **OpenAI** → the credentials form opens with AppBar title **"Add OpenAI key"**.
- [ ] **Base URL** is pre-filled to **`https://api.openai.com/v1`** and is editable.
- [ ] **API Key** field is empty, obscured by default, with a show/hide toggle and a helper link
      to OpenAI's key-management page.

### 3. OpenAI discovery → multi-select → batch create (AC-4, AC-6)

- [ ] Paste a real (test) OpenAI key → tap **"Connect"** → a spinner shows, then a
      **multi-select model list** appears (checkbox per model, debounced search field).
- [ ] Select **2** models → tap **"Create profiles"**.
- [ ] Pop back to the list → **2 new profiles** appear, each named from its model id
      (e.g. `gpt-5`, `gpt-5-mini`). Names with a colliding base get `-2` / `-3` suffixes.

### 4. Anthropic tile — flag-off (paste only) + x-api-key discovery (AC-3, AC-9, AC-4)

- [ ] Tap **Anthropic** → only the **"Paste API key"** sub-option is visible (the
      "Sign in with Anthropic Console" button is **HIDDEN** because the flag is off — it must NOT
      render, not merely be disabled).
- [ ] Paste a real (test) Anthropic Console key → tap **"Connect"** → discovery hits
      `https://api.anthropic.com/v1/models` with the **`x-api-key`** + `anthropic-version` headers
      (the user-typed base URL, if any, is ignored for Anthropic).
- [ ] Model list renders → select one → **"Create profiles"** → profile created.

### 5. "Other (OpenAI-compatible)" → discovery fails → manual fallback (AC-5)

- [ ] Tap **"Other (OpenAI-compatible)"** → leave the **Base URL empty** (or point it at an
      endpoint with no `/v1/models`) → enter any key → tap **"Connect"**.
- [ ] The form **auto-falls-back**: a banner reads *"We couldn't auto-detect models from this
      endpoint…"* (or equivalent) and a **manual "Model ID" text field** appears. The user is
      never stuck on an unrecoverable error.
- [ ] Type a model id → tap **"Create profile"** → one profile created with that id passed
      through **unchanged** (no LiteLLM-prefix rewrite, per §3.4).

### 6. Edit mode — locked Name Chip + editable Model on a legacy profile (AC-6, AC-7)

- [ ] Open an **existing (legacy) profile** for edit.
- [ ] The **Name** is rendered as a **non-editable `Chip`** (lock icon) with a tooltip:
      *"Name is auto-managed; create a new profile to change it."* — it cannot be typed into.
- [ ] The **Model** field **is** still editable (so a typo'd model id on an old profile can be
      fixed); saving keeps the locked name as the `POST /settings/profiles/{name}` path segment.
- [ ] A legacy profile with a hand-typed name (e.g. `my-favorite`) still renders and edits
      correctly via that same name.

---

## What Ralph added vs. deferred

**Added (client-side, this PRD — 10 lib files, ~1,786 insertions):**

- `llm_provider.dart` — `LlmProvider` enum + `LlmProviderTemplate` + `kBuiltInProviders` (5 verified templates).
- `model_discovery_service.dart` — per-provider `/v1/models` discovery (OpenAI/OpenRouter/Other Bearer,
  Anthropic `x-api-key`, Google query-param key never logged), sealed `ModelDiscoveryResult`.
- `provider_picker_screen.dart` — the "Add LLM provider" picker (5 tiles).
- `provider_credentials_screen.dart` — BYOK form + discovery + manual fall-back + Anthropic two-sub-options.
- `provider_select_models_screen.dart` — multi-select model list + collision-suffixed batch create.
- `anthropic_oauth_flag.dart` + `anthropic_oauth_service.dart` — flag-gated Console OAuth PKCE (flag `false`).
- `llm_profiles_screen.dart` — FAB → picker, empty-state CTA, hidden create-mode Name, edit-mode locked-name Chip.
- `default_model_step.dart` — onboarding card routes into the picker (thin entry point).
- `app.dart` — 3 new routes (`/settings/profiles/new`, `.../new/byok/:providerId`, `.../new/select-models`).

**Deferred (human-only, NOT done by Ralph):**

- This 6-step emulator walkthrough — **Joseph runs E2E** (above).
- Anthropic Console OAuth client registration + `client_id` embed + flipping
  `kAnthropicConsoleOauthEnabled` → `true` (§3.5 runbook). The OAuth code path is shipped but
  dormant behind the compile-time flag until that registration lands.

---

## Notes

- No server overlay / upstream OpenHands Python changes — the server still receives the same
  `{model, base_url, api_key}` triple; the client just constructs it smarter (PRD §3.1).
- The Name field is **hidden, not removed** — `name` is still the server's URL path key
  (`POST /settings/profiles/{name}`); auto-derivation + the edit-mode locked Chip honour the
  user's "no name field" intent without an upstream rename endpoint (PRD §0.3).
- Google + Anthropic discovery hardcode their canonical hosts; the Base URL field is hidden for
  those two providers because their endpoints are fixed (PRD §0.2).
