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
