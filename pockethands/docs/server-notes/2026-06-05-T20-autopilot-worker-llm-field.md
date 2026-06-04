# T20 — Autopilot **Worker** LLM profile slot

## ### Needs server field

The project-defaults Models picker (T20) wires four real LLM-profile override
slots and renders a **Worker** row as a disabled placeholder, because there is
**no server-side field for it yet**.

### Ground truth (server schema)

`.pockethands-patches/v0/openhands/server/push/project_settings_schema.py`
defines the canonical per-project `llm` block as exactly five slots:

```python
_LLM_KEYS = (
    "default_profile",
    "default_autopilot_profile",
    "autopilot_oracle_profile",
    "autopilot_oracle_prime_profile",
    "sentinel_review_profile",
)
```

The validator is **fail-closed** (`_reject_unknown(value, _LLM_KEYS, "llm")`), so
sending `llm.autopilot_worker_profile` from the app today would 422. That is why
the app does NOT write the Worker slot — it only shows it as "coming soon".

### What the server needs (when prioritised)

To make the Worker row functional, add one key to the schema overlay:

1. Append `"autopilot_worker_profile"` to `_LLM_KEYS` in
   `project_settings_schema.py` (validated as `str | None`, same as the others).
2. Read/merge it wherever the autopilot loop resolves its per-task sub-agent
   ("worker") profile — see `docs/RALPH_ORACLE_WORKER_SPLIT.md` for the split.
3. Mirror it in the app: add `autopilotWorkerProfile` to
   `lib/features/settings/project_settings/project_settings_model.dart`
   (`_LLM_KEYS` parse/toJson/copyWith), a `setAutopilotWorkerProfile` on
   `project_settings_controller.dart`, then flip the disabled placeholder in
   `_ModelsGroup` (`project_settings_screen.dart`) to a real `_modelTile(...)`.

This requires a Docker rebuild + WSL redeploy of the OpenHands server, so it is
deliberately deferred per the PocketHands loop guardrail ("Prefer client-only
fixes; server changes are overlays needing a redeploy — note + keep going").

### Per-user isolation (AGENTS.md §3)

Any server-side resolution of the worker profile must key strictly on each
user's OWN settings file — never cross-user.
