---
tags: [project-doc, pockethands, ralph, wsl, setup, claude-cli, tmux]
date: 2026-05-23
status: complete — install + auth verified on the dev WSL host (one-time setup, re-do per WSL host)
related: [RALPH_ON_POCKETHANDS.md, ralph_push_setup.md, AGENT_PROVISIONING_OVERVIEW.md]
---

# Ralph WSL host setup — `claude` CLI + tmux (T-RP-J1)

## What this covers

Phase J of the Ralph-on-Pockethands rollout puts the Ralph autonomous loop
inside the Pockethands WSL host (per PRD §4 architecture). The loop is driven
by the `claude` CLI running inside a `tmux` pane that the supervisor watches
via `tmux pipe-pane`. Before any of the supervisor / REST / Flutter code can
talk to a real loop, the WSL host itself needs:

1. `tmux` — pane lifecycle + `pipe-pane` for the live stream.
2. `claude` CLI (`@anthropic-ai/claude-code`) — the agent the loop drives.
3. A Claude Max subscription logged in via interactive browser auth.

This is the **one-time setup PRD §9 / T-RP-J1 documents**. The code-side work
is the `RALPH_QUESTION severity: user_blocking` mechanism that pauses the loop
until a human pastes the OAuth code; the *runtime* enrollment is what this
guide walks through. Re-run it for any new WSL host.

> **Why this is user-blocking.** Claude Max OAuth requires a real browser
> redirect + paste-back of the one-time code that arrives in the browser. The
> oracle agent can neither open the browser nor read the user's email/clipboard
> for the code. The loop must HALT and wait for the human.

---

## §1 — Prerequisites

Confirm before starting. All four must be true:

- WSL2 distro running on the Pockethands Windows host.
- A `claude` Linux user with shell access (`/home/claude` exists).
- Outbound HTTPS to `claude.ai` + `api.anthropic.com` (OAuth + agent traffic).
- A Claude **Max** subscription (Pro / API-only accounts won't drive the loop
  — the `claude` CLI subscription check at startup will reject them).

SSH into WSL as the `claude` user before running anything below
(`ssh claude@<wsl-tailscale-ip>` from the Mac dev host — currently
`100.74.102.102` on this project's Tailscale net).

---

## §2 — Install `tmux`

```bash
sudo apt-get update
sudo apt-get install -y tmux

# Verify:
tmux -V
# → expected: tmux 3.4 (or newer)
```

Any tmux ≥ 3.0 is fine — the supervisor only uses `new-session -d`,
`send-keys`, `pipe-pane`, `capture-pane`, and `kill-session`, all stable for a
decade. Apt's default on Ubuntu 22.04+ is already 3.x.

---

## §3 — Install Node.js (required by the `claude` CLI)

The `claude` CLI is shipped as an npm package. Use Node ≥ 18.

```bash
# If node isn't already installed:
curl -fsSL https://deb.nodesource.com/setup_20.x | sudo -E bash -
sudo apt-get install -y nodejs

# Verify:
node --version    # → v20.x.x or newer
npm  --version    # → 10.x.x or newer
```

Other install paths (nvm, asdf) work too — only the resulting `node`/`npm`
binary versions matter to the CLI.

---

## §4 — Install the `claude` CLI

```bash
sudo npm install -g @anthropic-ai/claude-code

# Verify:
which claude          # → /usr/bin/claude or /usr/local/bin/claude
claude --version      # → 2.x.x (Claude Code)
```

`sudo` puts the binary on `$PATH` system-wide (the global npm prefix is owned
by root). If you'd rather keep node user-local, configure npm with a user
prefix (`npm config set prefix ~/.npm-global` + add `~/.npm-global/bin` to
`PATH`) **before** the install — but then *every* invocation of the loop's
`ralph_run.sh` must inherit that PATH, which is fragile under systemd. The
PRD assumes system-global install.

---

## §5 — Interactive Claude Max login (the user-blocking step)

This is the step the oracle cannot do. The user **must** sit at the Mac /
phone, open a browser tab manually, sign in to Claude, copy the OAuth code,
and paste it into the WSL `claude` CLI.

### §5.1 — Start the login flow on WSL

```bash
# As the `claude` user, on the WSL host:
claude auth login
```

The CLI prints a URL like:

```
Open this URL in your browser to sign in:
  https://claude.ai/cli/oauth?code=xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx

After signing in, paste the one-time code shown on the page back here:
```

### §5.2 — Complete the OAuth dance

1. Copy the URL.
2. Open it in the browser you normally use for Claude.ai (the one signed in
   with the Claude Max account). Any device — Mac, phone, anything with a
   browser — works.
3. Sign in if prompted. Approve the CLI grant.
4. The browser shows a one-time code (a long hex string).
5. Paste that code back into the WSL terminal at the prompt and press Enter.

The CLI confirms with `Signed in as <email> (Max subscription)`.

### §5.3 — Verify the login stuck

```bash
claude auth status
# Expected output:
#   loggedIn: true
#   subscriptionType: max
#   email: <your-claude-max-email>
```

If `subscriptionType` is anything but `max`, the loop will refuse to start —
swap accounts (`claude auth logout` → §5.1 again with the Max account).

### §5.4 — When this guide is run again

Auth tokens are stored under `~/.config/claude/` for the WSL user. They
persist across `tmux` sessions, ssh disconnects, and the WSL2 distro
suspending. They do **not** persist across:

- Re-creating the `claude` user (token is in the user's home dir).
- Switching Max accounts (run `claude auth logout` then re-do §5).
- Token expiry (rare — typically months). Symptom: a loop iter exits with
  an HTTP 401 from `api.anthropic.com`; resolve by re-running §5.

This project hit token expiry once already — see
`.ralph/questions/answered/Q-20260522T201612Z-iter30-T-RP-J4-wsl-claude-auth-401.md`
for the audit trail (resolved by re-authing with a different Max account).

---

## §6 — Acceptance checks for T-RP-J1

Run these as the `claude` user on the WSL host. All four must pass.

```bash
# (1) tmux runnable
tmux -V                # → "tmux 3.x" (non-error exit 0)

# (2) claude CLI runnable
claude --version       # → "2.x.x (Claude Code)" (non-error exit 0)

# (3) claude logged in with Max
claude auth status     # → loggedIn: true, subscriptionType: max

# (4) tmux + claude compose (smoke test — kills itself after one message)
tmux new-session -d -s ralph-j1-smoke "claude --print 'reply with the single word OK' && sleep 2"
sleep 8
tmux capture-pane -t ralph-j1-smoke -p | tail -5
tmux kill-session -t ralph-j1-smoke 2>/dev/null || true
# → the captured pane should contain "OK"
```

If all four pass, T-RP-J1 is complete. Proceed to **T-RP-J2** (the
`install_ralph_bin.sh` script that copies the Mac-side ralph scripts to
`/home/claude/openhands-ralph/bin/` on this WSL host).

---

## §7 — Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `claude: command not found` | npm global prefix not in PATH for the shell that ran the install | `which npm` + `npm config get prefix`; ensure `<prefix>/bin` is in `$PATH` (`.bashrc`, `.zshrc`). If installed under `sudo`, the binary is in `/usr/bin/` or `/usr/local/bin/` — both should already be on PATH. |
| `claude auth login` opens nothing | The CLI prints a URL — you must open it manually in your own browser. There is no headless flow. | Copy the printed URL into any browser signed in to Claude.ai. |
| `subscriptionType: pro` after login | Logged in with the wrong account. | `claude auth logout` → re-do §5 with the Max-subscribed account. |
| HTTP 401 from a loop iter, days/weeks later | Token expired / was revoked from `claude.ai/settings/connections`. | Re-do §5 (no other state needs to change). |
| `tmux: not found` after install | Wrong distro selected on Windows (the install went into a different WSL distro). | `wsl -l -v` from Windows → confirm the running distro; `wsl -d <name> -u claude` to land in the right one before re-running §2. |
| `claude --print` hangs forever in §6's smoke test | Outbound HTTPS to `api.anthropic.com` blocked by firewall / proxy. | Confirm `curl -sS https://api.anthropic.com/` returns *something* (even a 404 from the root is fine — proves reachability). Open the firewall if not. |

---

## §8 — Where this fits in the bigger picture

- **PRD §9 / Phase J:** T-RP-J1 → T-RP-J2 (install scripts) → T-RP-J3 (MCPs)
  → T-RP-J4 (GO/NO-GO bash-loop smoke test) → rest of Phase J.
- **PRD §4 architecture:** the `claude` CLI here runs *inside* a tmux pane the
  Python supervisor (`.pockethands-patches/v0/openhands/server/services/ralph_supervisor.py`)
  spawns via `ralph_run.sh`. The supervisor never invokes `claude` directly.
- **The five MCPs (T-RP-J3)** that the WSL `claude` install eventually needs —
  `sentinel`, `obsidian`, `mempalace`, `playwright`, `marionette` — are
  registered *after* this guide finishes (see PRD §9 Phase J / T-RP-J3 and
  the answered question
  `.ralph/questions/answered/Q-20260522T101530Z-iter27-T-RP-J3-mcp-registration.md`
  for the connectivity matrix).
- **`AGENTS.md` rule 1:** never edit `openhands/server/*` on the Mac — the
  Python that talks to this WSL host lives in `.pockethands-patches/v0/` and
  is deployed to the WSL host as an overlay. This guide describes WSL-host
  setup only; it does *not* deploy any Python.
