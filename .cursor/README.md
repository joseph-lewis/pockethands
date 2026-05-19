# .cursor/ in this repo

This directory is a **verbatim mirror** of the user's `~/.cursor/` global Cursor config at the time of `T-AP-B1` in `POCKETHANDS_AGENT_PROVISIONING_PLAN.md` — with the **secret-bearing `mcp.json` replaced by a redacted `mcp.json.example`**. It exists so:

1. Cursor sessions on this project pick up the same MCP servers, rules, and skills the user has globally configured — no per-project re-setup (after they hydrate `mcp.json` locally, see below).
2. The server-side auto-import (Phase E of the agent provisioning plan) can read these files and translate the portable subset into the user's OpenHands per-user namespace.

## Security note — mcp.json contains live tokens

`~/.cursor/mcp.json` (the user's global file, the source of this mirror) contains live `OBSIDIAN_API_KEY`, `SENTINEL_API_TOKEN`, and a `magic` `API_KEY` in `env:` blocks. **The PRD §5 T-AP-B1 plan ("copy verbatim") is overridden here by the universal guardrail line 19 ("Never commit secrets") and by prior oracle answers** (`.ralph/questions/answered/Q-20260519T095250Z-iter4-AGENTS-md-secrets.md`, `.ralph/questions/answered/Q-20260519T100511Z-iter6-T-AP-A4-push-secrets-in-history.md`).

Concretely:

- **`.cursor/mcp.json.example`** is committed. It contains the verbatim structure of the upstream file with the three credential values replaced by `${OBSIDIAN_API_KEY}`, `${SENTINEL_API_TOKEN}`, and `${MAGIC_API_KEY}` placeholders. This is the audit-safe, public-readable copy.
- **`.cursor/mcp.json`** is in `.gitignore`. It is hydrated locally per-developer by copying the example file and substituting the real values from the host's keyring or from `~/.cursor/mcp.json`. Never commit it.

### Why we did not commit the live tokens even though the repo is private

- Private repos still leak — through forks the user grants to collaborators, AI prompt-log mirrors (AI2 / RepoMemoryReader / MemPalace mining), CI runners with cached checkouts, future visibility flips, exfil via a compromised dev machine, and ordinary `git filter-repo` mistakes.
- Audit checkboxes ("are credentials in source control?") are answered "yes/no" — they don't care whether visibility is `private`.
- Phase F replaces Mac-localhost MCP endpoints (`http://127.0.0.1:7777` for Sentinel etc.) with `mcp-<name>.internal:port` URLs once the docker-compose-hosted MCPs are running — at which point the host-side tokens become dead and these example values stop being useful even as placeholder stand-ins. By the time anyone reads this README in anger, the example file's placeholder names (`OBSIDIAN_API_KEY` etc.) will already match the env vars the server-side MCPs read from `/home/claude/openhands-mcp/.env`.

## How to hydrate `mcp.json` locally

```bash
# Option A — copy from your global Cursor config (assumes you have the live values there):
cp ~/.cursor/mcp.json .cursor/mcp.json

# Option B — start from the example and edit in your real tokens:
cp .cursor/mcp.json.example .cursor/mcp.json
$EDITOR .cursor/mcp.json      # replace ${OBSIDIAN_API_KEY} etc. with real values
chmod 600 .cursor/mcp.json     # private-ish at filesystem layer too
```

The Sentinel and Obsidian tokens are documented (with sidecar-file pointers) in the repo-root `AGENTS.md` redaction conventions — see that file for the canonical "where credentials live on disk" map.

## If you find a live token in this directory committed to git

That is a CRITICAL security incident. Do this immediately:

- Rotate `SENTINEL_API_TOKEN` (Sentinel admin → Settings → API Tokens → revoke + regenerate).
- Rotate `OBSIDIAN_API_KEY` (Obsidian Local REST API plugin → Settings → regenerate key).
- Rotate the `magic` API_KEY at 21st.dev's dashboard.
- Force-push history rewrite to remove the old values (`git filter-repo --invert-paths --path .cursor/mcp.json`).
- File an incident note under `/Users/bigsms/notes/openhandapp/AP_INCIDENT_*.md` capturing what leaked, where, and when.

## What's in here (structure)

- `mcp.json.example` — placeholder-only MCP server map (committed).
- `mcp.json` — live MCP server map (gitignored, hydrate locally).
- `rules/*.md` — 3 user-rule markdown files (`cursor-claude-sync`, `ralph-progress-trigger`, `ralph-trigger`).
- `skills/{goal,ralph,ralph-progress,sync-cursor-to-claude}/` — 4 cross-product skills.
- `skills-cursor/{babysit,canvas,create-hook,create-rule,create-skill,create-subagent,migrate-to-skills,sdk,shell,split-to-prs,statusline,update-cli-config,update-cursor-settings}/` — 13 Cursor-product-specific skills.

The contents of `rules/` and `skills/` and `skills-cursor/` are byte-for-byte copies of the upstream `~/.cursor/` tree, **except** for one redaction in `skills/ralph/SKILL.md` where the 9router admin password was replaced with a `~/.config/openhandapp/ai2_admin` sidecar-file pointer — same convention `AGENTS.md` uses.
