# WSL MCP connectivity checklist

> Audience: a Claude session running directly inside WSL on the Windows dev box.
> Goal: verify all 5 MCPs (sentinel, playwright, obsidian, mempalace, marionette)
> are reachable from the WSL `claude` CLI, and — when one is NOT reachable —
> know whether the cause is a code/registration bug or a missing external service
> that simply needs to be started.
>
> This document is the Mac-side deliverable for tracker task **T-MCP-INT1a**.
> Tracker task **T-MCP-INT1b** is the deferred WSL-side execution of the steps
> below (which a Mac-side iter cannot run — see `.ralph/journal.md`
> iter-077..092 for the recurring "WSL host not SSH-reachable" rationale that
> forces this Ra/Rb chunking for every WSL-execution task).

---

## §1 — The command to run on WSL

In a WSL shell on the Windows host, as the `claude` user:

```bash
claude mcp list
```

That single command is the entire probe. It enumerates every MCP server the
WSL `claude` CLI is configured to launch (from `~/.claude.json` user-scope and
any project-scope `.mcp.json`), spawns each one, and reports either
`✓ Connected` or `✗ Failed to connect` per server. The CLI does NOT cache —
each invocation re-spawns and re-probes, so a stale `✓` is not a thing here.

No flags are needed. Do not pass `--scope` or `--project` — the bare command
already aggregates all scopes the way Claude itself sees them at chat time.

> **Why this exact command and not a deeper probe?** The acceptance criterion
> for both T-MCP-INT1a (this checklist) and T-MCP-INT1b (its execution
> evidence) is reconciling `claude mcp list` output against the 5-row matrix
> below. Deeper per-MCP smoke tests (`mcp__obsidian__obsidian_list_notes`,
> `mcp__marionette__getScreenDescription`, etc.) are captured by tasks
> T-MCP-O2, T-MCP-R7b et al. and are out of scope for this checklist.

---

## §2 — Expected output (the 5-MCP success row reconciliation)

The exact paths printed by `claude mcp list` depend on how each MCP was
installed on this WSL host (per the iter-27 oracle answer at
`.ralph/questions/answered/Q-20260522T101530Z-iter27-T-RP-J3-mcp-registration.md`).
Each row's `Connected` status is what gates the checklist — the path string
itself is informational.

Expect five rows, in any order, ALL ending `✓ Connected`:

| MCP | Expected `claude mcp list` row (path-shape) | Required for ✓ Connected |
|---|---|---|
| `sentinel` | `sentinel: <connector command> - ✓ Connected` (typically an SSE/HTTP connector pointing at the Mac Core sentinel container via Tailscale `100.x.x.x:PORT`) | Mac awake + Docker running + sentinel-core container up |
| `playwright` | `playwright: npx @playwright/mcp@latest - ✓ Connected` (or pinned version) | Nothing external — Chromium auto-downloads on first use |
| `obsidian` | `obsidian: npx obsidian-mcp-server@3.2.1 - ✓ Connected` (env: `OBSIDIAN_API_KEY=...`, `OBSIDIAN_REST_URL=http://100.112.195.57:27123`) | Mac Obsidian app open + Local REST API plugin enabled + Mac launchd socat proxies loaded |
| `mempalace` | `mempalace: /home/claude/.local/share/pipx/venvs/mempalace/bin/python -m mempalace.mcp_server - ✓ Connected` | Nothing external — WSL has its own local palace at `/home/claude/.mempalace/` |
| `marionette` | `marionette: /home/claude/.pub-cache/bin/marionette_mcp - ✓ Connected` (Dart binary from `dart pub global activate marionette_mcp`) | Nothing for ✓ Connected — see §3 for the "useful-vs-merely-listed" distinction |

A reference snapshot of what the iter-27 oracle session actually saw (paraphrased
from `.ralph/questions/answered/Q-20260522T101530Z-iter27-T-RP-J3-mcp-registration.md`):

```
$ claude mcp list
sentinel:    <sentinel-core URL on Tailscale> - ✓ Connected
playwright:  npx @playwright/mcp@latest - ✓ Connected
obsidian:    npx obsidian-mcp-server@3.2.1 - ✓ Connected
mempalace:   /home/claude/.local/share/pipx/venvs/mempalace/bin/python -m mempalace.mcp_server - ✓ Connected
marionette:  /home/claude/.pub-cache/bin/marionette_mcp - ✓ Connected
```

That's a passing reconciliation: 5 servers, all `✓`, paths match the
registration-method column. The T-MCP-INT1b evidence file at
`.ralph/iterations/wsl-evidence/T-MCP-INT1-evidence.md` will paste the actual
output and walk through this table row-by-row.

---

## §3 — Per-MCP warning conditions (the "✓ Connected but…" gotchas)

`✓ Connected` from `claude mcp list` proves the MCP **server process starts and
its stdio/HTTP handshake completes**. It does NOT prove every tool the MCP
exposes will succeed — that depends on the MCP's own external dependencies.
Use this section to disambiguate between a registration bug and a "service is
down" condition.

### sentinel — `✓ Connected` requires the Mac sentinel-core container

- **Warning:** `✗ Failed to connect` here means the **Mac** is asleep, the
  **Mac Docker** is not running, or the **sentinel-core container** has
  crashed. The WSL side is just a thin Tailscale client to the Mac-hosted
  sentinel; it has nothing of its own to fail.
- **Resolution ladder (in order):**
  1. From WSL: `tailscale status` (or curl the sentinel host:port). If
     unreachable → wake the Mac, check Tailscale on both sides.
  2. From Mac: `docker ps | grep sentinel-core` — must show a running
     container. If missing → the user must start it (see the Sentinel
     project's own runbook).
  3. Only after both pass: re-run `claude mcp list` on WSL.
- **What a ✓ Connected here does NOT prove:** that Sentinel's
  `sentinel_review` will return a non-error report. A passing `mcp list`
  + a failing `sentinel_review` usually means the sentinel-core container is
  up but its upstream provider (Anthropic API or local 9router) is rate-limited
  or offline — a deeper failure mode out of scope for this checklist.

### playwright — fully self-contained, no warning conditions

- **Warning:** essentially none. `✗ Failed to connect` for playwright means
  `npx` itself failed (WSL has no internet, Node is broken, or the
  `@playwright/mcp` package was removed from the npm registry).
- **Resolution:** `node --version && npx --version && npx @playwright/mcp@latest --help`.
  If all three succeed → re-run `claude mcp list`. If any fails → fix Node/npm,
  not the MCP registration.
- **What a ✓ Connected here does NOT prove:** that `mcp__playwright__browser_navigate`
  will succeed against a given URL — that needs the URL to be reachable from
  WSL (firewall, DNS, etc.).

### obsidian — `✓ Connected` requires the Mac Obsidian app to be open

- **Warning:** `✗ Failed to connect` means either (a) the Mac Obsidian app is
  closed, (b) the Local REST API plugin is disabled inside Obsidian, or (c)
  the Mac launchd socat proxies `com.bigsms.obsidian-tailscale-proxy[.insecure]`
  are not loaded (see iter-077 journal + iter-077 success notes). The WSL
  obsidian-mcp-server is a thin REST client and cannot bring up the upstream
  service on its own.
- **Resolution ladder:**
  1. From WSL: `curl http://100.112.195.57:27123/` — expect HTTP 200 +
     `"authenticated":true` after passing the bearer header
     `-H "Authorization: Bearer $OBSIDIAN_API_KEY"`. If non-200 → upstream is
     down; fall through.
  2. On Mac: confirm Obsidian app is in the foreground or dock, open the
     vault, then in `Settings → Community plugins → Local REST API`, confirm
     "Enable HTTP server" + "Enable HTTPS server" are ON.
  3. On Mac: `launchctl list | grep obsidian-tailscale-proxy` — expect two
     plists loaded (the TLS-27124 and HTTP-27123 variants). If missing →
     `launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.bigsms.obsidian-tailscale-proxy[.insecure].plist`.
  4. Re-run `claude mcp list` on WSL.
- **What a ✓ Connected here does NOT prove:** that arbitrary `obsidian_*`
  tool calls will succeed — they additionally need the requested note/folder
  to exist in the vault.

### mempalace — fully self-contained, no warning conditions

- **Warning:** essentially none. `✗ Failed to connect` for mempalace means
  the pipx-installed `mempalace` package is broken or the local palace at
  `/home/claude/.mempalace/` was deleted/corrupted.
- **Resolution:** `pipx list | grep mempalace` (expect installed), then
  `python3 -m mempalace.mcp_server --help` (expect non-error). If the
  palace dir is missing, recreate per T-MCP-M1 and re-run.
- **What a ✓ Connected here does NOT prove:** that semantic-search queries
  will return relevant results — that depends on what's been mined into the
  WSL palace (which is independent of the Mac palace; see iter-080 notes
  about the deferred OpenHandApp-into-WSL-palace mining step).

### marionette — `✓ Connected` only proves the server process starts (NOT app-ready)

- **The critical gotcha:** `marionette: ✓ Connected` in `claude mcp list`
  **does NOT** mean a Flutter app is reachable. It only means the Dart
  binary at `/home/claude/.pub-cache/bin/marionette_mcp` launched and its
  stdio handshake succeeded — that is, the **MCP server-process starts**.
  The actual usability of `marionette_*` tools (`connect`,
  `getScreenDescription`, `tap`, `takeScreenshot`) needs THREE more things
  layered on top, none of which `claude mcp list` checks:
  1. The Windows-host **Android emulator is running** (e.g.,
     `emulator-5554` — see `pockethands/scripts/start_emulator.sh` from
     T-MCP-R5a).
  2. The **Flutter app is running in debug mode** on that emulator (see
     `pockethands/scripts/run_flutter_debug.sh` from T-MCP-R6a).
  3. The captured **VM service URI is correct and reachable** from WSL
     (see `/tmp/marionette_vm_uri.txt` from T-MCP-R6a + the URI-property
     rules in `.ralph/docs/marionette-e2e-runbook.md` §1).
- **Resolution:** if `claude mcp list` shows `marionette: ✓ Connected` but
  `mcp__marionette__connect` fails, the diagnosis is upstream (emulator
  or app), NOT the MCP registration. Walk
  `.ralph/docs/marionette-e2e-runbook.md` §Preconditions instead of
  re-installing the marionette MCP.
- **What a ✗ Failed to connect here DOES mean:** Dart toolchain or
  pub-cache-bin is broken on WSL. Re-run T-MCP-R1 (`dart --version`) and
  T-MCP-R2 (`dart pub global activate marionette_mcp`).

---

## §4 — Reference: the iter-86 MCP connectivity matrix guardrail

This checklist is the per-iter-procedure that operationalises the static
diagnostic matrix added to `.ralph/guardrails.md` in **iter-086**
(2026-05-24, task T-MCP-INT2). That guardrail (under "Project-specific rules"
→ `[2026-05-24 16:30] MCP connectivity matrix — when each MCP is reachable`)
is the canonical "which-MCPs-need-which-external-services" table; this file is
the action runbook that uses it.

The guardrail's `Rule going forward` says:

> Use the table below as the diagnostic ladder when an MCP shows
> `✗ Failed to connect` or hangs. Don't change code until you've verified the
> matching external dependency is up. Tracker task T-MCP-INT2.

This checklist's §3 implements that rule per-MCP. The mapping is one-to-one:

| iter-86 guardrail row | This checklist's §3 sub-section |
|---|---|
| `sentinel` — Mac-host gated | §3.1 (sentinel) |
| `playwright` — Yes (fully local) | §3.2 (playwright) |
| `obsidian` — Mac-app gated | §3.3 (obsidian) |
| `mempalace` — Yes (fully local) | §3.4 (mempalace) |
| `marionette` — emulator+app gated | §3.5 (marionette) |

The guardrail's diagnostic notes (sentinel-Mac-host-gating,
obsidian-Mac-app-gating, marionette-✓Connected-vs-actually-usable, and the
WSL-not-SSH-reachable lesson from iter-077..086) are all reflected in the
per-MCP resolution ladders above — keeping the runbook self-contained without
forcing a guardrail re-read at each invocation.

If the guardrail and this checklist drift in the future, the **guardrail is
authoritative** (it's the long-term project memory; this checklist is the
operational sibling document and must be updated to match).

---

## §5 — Evidence for T-MCP-INT1b

When the WSL-side iter executes this checklist, capture a transcript at:

```
.ralph/iterations/wsl-evidence/T-MCP-INT1-evidence.md
```

Include, in order:

1. Identity probes: `whoami`, `hostname`, `claude --version` (so future
   readers know which WSL user/host the snapshot is from).
2. The bare command + its full output: `claude mcp list 2>&1`.
3. A row-by-row reconciliation table — one row per MCP — with columns:
   `MCP | Status from §2 | Status observed | Path matches §2 expected? | Notes`.
4. For each `✗ Failed to connect` (if any): the resolution-ladder step that
   diagnosed the cause + the action taken + the re-probe output.
5. A final one-line verdict: `ALL 5 ✓ Connected — INT1 PASS` OR
   `<N> of 5 ✓ Connected — INT1 PARTIAL (causes documented above)`.

The iter-085 R4b / iter-088 R5b / iter-090 R6b / iter-092 R7b
deferral-as-completion pattern applies here too: if a future Mac-side iter
picks up T-MCP-INT1b without an SSH-reachable WSL host, it should write a
deferral placeholder mirroring those evidence files' YAML-frontmatter
structure (status=DEFERRED, deferred_by=iter-NNN, deferral_reason="WSL host
not SSH-reachable from this Mac session", depends_on=R5b+R6b+R7b deferred
upstream) rather than block the loop.
