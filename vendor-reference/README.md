# `vendor-reference/` — Upstream source-of-truth snapshots

This directory vendors **read-only reference copies** of upstream code that the
PocketHands/GoCode server depends on at runtime but that is **not authored in
this repo** (it ships inside the Docker base image as a pip dependency).

## Why this exists

Per `AGENTS.md` rule 1, the Mac repo is the **source of truth** so the server can
be redeployed fresh anywhere (a new AWS box, a replacement Windows box) if the
current host dies. Our own server overlays already live in
`.pockethands-patches/v0/…`. But the **base agent behaviour** — the system-prompt
templates, the prompt renderer, the skills/repo-memory folding logic — lives in
the upstream **`openhands-sdk`** pip package baked into the base image. If we only
have the *image* and not the *source*, then:

- We can't read/audit what the agent is actually told at the prompt level without
  shelling into a running container.
- If the image is lost AND the exact upstream SDK version is yanked/changed, we
  cannot reproduce the same agent behaviour.

So we vendor a faithful snapshot of the prompt-relevant SDK assets here.

> ⚠️ **This is a REFERENCE snapshot, NOT a build input.** Nothing in
> `vendor-reference/` is `COPY`-ed into any Dockerfile. The running server still
> uses the SDK from the pip install in the base image. These files exist so a
> human (or agent) can read the exact prompt text, and so we have a recoverable
> record if upstream disappears. **Do not edit these files to change server
> behaviour** — that would have zero effect. To change the prompt, either (a) pin
> a different SDK version in the base image, or (b) inject via our
> `system_message_suffix` overlay seam (see
> `docs/SYSTEM_PROMPT_ASSEMBLY_EXPLAINED.md`).

## What's here

### `openhands-sdk-1.22.1/`

Captured from `pockethands-openhands:e3d9abf-patches-v57` on **2026-06-07**.
SDK version: **OpenHands SDK v1.22.1** (`github.com/OpenHands/software-agent-sdk`).
Source path inside the image:
`/app/.venv/lib/python3.13/site-packages/openhands/`.

Contents (the prompt-assembly-relevant subset only — not the whole SDK):

| Path | What it is |
|---|---|
| `sdk/agent/prompts/system_prompt.j2` | The **default base system prompt** ("You are OpenHands agent…"), incl. the `<MEMORY>` block that tells the agent to use `AGENTS.md`. This is **Layer 1** in the assembly doc. |
| `sdk/agent/prompts/system_prompt_planning.j2` | Base prompt for the **Plan** agent (selected via `system_prompt_filename` override in our overlay). |
| `sdk/agent/prompts/system_prompt_interactive.j2` | Interactive-mode variant. |
| `sdk/agent/prompts/system_prompt_long_horizon.j2` | Long-horizon variant. |
| `sdk/agent/prompts/system_prompt_tech_philosophy.j2` | Tech-philosophy fragment. |
| `sdk/agent/prompts/model_specific/*.j2` | Per-model prompt addenda (anthropic_claude, google_gemini, openai gpt-5 / gpt-5-codex). |
| `sdk/agent/prompts/in_context_learning_example*.j2` | ICL examples appended to the prompt. |
| `sdk/agent/prompts/security_policy.j2`, `security_risk_assessment.j2`, `self_documentation.j2` | Security + self-doc prompt fragments. |
| `sdk/context/prompts/templates/system_message_suffix.j2` | **The seam our overlay injects into.** Renders `repo_skills` (AGENTS.md / microagents → `<REPO_CONTEXT>`), `available_skills_prompt` (`<SKILLS>`), our `system_message_suffix`, and `secret_infos` (`<CUSTOM_SECRETS>`). |
| `sdk/context/prompts/templates/skill_knowledge_info.j2`, `ask_agent_template.j2` | Skill-knowledge + ask-agent templates. |
| `sdk/context/prompts/prompt.py`, `__init__.py` | The **PromptManager / prompt renderer** that loads + renders these `.j2` files. |
| `sdk/context/condenser/prompts/summarizing_prompt.j2` | Conversation-condenser summarisation prompt. |
| `sdk/llm/utils/model_prompt_spec.py` | Maps a model → which model-specific prompt addendum to use. |

## How to refresh this snapshot

When you bump the SDK version in the base image, re-capture:

```sh
# From the Mac. Streams a tar of the prompt assets out of the image over SSH.
# (Replace the image tag with the current one from /home/claude/openhands-app.env.)
IMG=pockethands-openhands:e3d9abf-patches-v57
DEST=vendor-reference/openhands-sdk-<NEW_VERSION>
mkdir -p "$DEST"

{
cat <<'SCRIPT'
IMG_INNER=pockethands-openhands:e3d9abf-patches-v57
docker run --rm --entrypoint bash "$IMG_INNER" -c '
SDK=/app/.venv/lib/python3.13/site-packages/openhands
cd "$SDK"
tar -cf - \
  sdk/agent/prompts \
  sdk/context/prompts \
  sdk/context/condenser/prompts \
  sdk/llm/utils/model_prompt_spec.py
'
SCRIPT
} | sshpass -p "$(cat ~/.config/openhandapp/wsl_password)" ssh -o StrictHostKeyChecking=no \
      MVRAdmin@100.74.102.102 'wsl -d Ubuntu-24.04 --user claude -- bash -s' \
      2>/dev/null | tar -xf - -C "$DEST"

find "$DEST" -name '__pycache__' -type d -exec rm -rf {} +
```

Then bump the version in this README's table heading and in
`docs/SYSTEM_PROMPT_ASSEMBLY_EXPLAINED.md`.

## See also

- `docs/SYSTEM_PROMPT_ASSEMBLY_EXPLAINED.md` — the full 5-layer assembly map and
  how our overlay prepends onto the `system_message_suffix` seam.
- `.pockethands-patches/v0/openhands/app_server/app_conversation/live_status_app_conversation_service.py`
  — where our overlay builds `AgentContext(system_message_suffix=…)`.
