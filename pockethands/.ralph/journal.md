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
