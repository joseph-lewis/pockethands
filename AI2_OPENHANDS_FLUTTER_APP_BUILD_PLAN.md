---
tags: [project-doc, alerc8, ai2-bridge, openhands, flutter, mobile-app, build-plan, handoff]
date: 2026-05-18
status: planned
project: alerc8
---
# AI2 + OpenHands Flutter App — Build Plan

> **Read this first when starting work on the Flutter mobile client for OpenHands.** This is the single source of truth for what we're building, why each feature exists, and the order to build it in.
>
> Companion doc: `docs/AI2_PTY_BRIDGE_HANDOFF_MASTER.md` (the upstream LLM endpoint this app will point at).

---

## 1. What we're building (one paragraph)

A **Flutter mobile app** ("PocketHands", working title) that acts as a native iOS/Android front-end for a **self-hosted OpenHands server** running on the Windows/WSL box behind `ai2.jeltechsolutions.com`. The OpenHands server uses our existing **AI2 Claude-PTY bridge** (`https://ai2.jeltechsolutions.com/v1`) as its LLM provider, so every agent run draws from our Claude Max subscriptions instead of paid API credits. The app is a personal-use Cursor-on-your-phone: pick a project, pick a model, talk to an agent that's actually editing real cloned repos in Docker sandboxes, and walk away with your screen locked while it works.

**Scope is small-group personal use.** Currently 2 users (me + my brother), maybe a couple more later. We are NOT building a public SaaS, but we **do** need real per-user isolation: each user signs in with their own GitHub account, sees only their own projects, only their own chats, only their own profiles/skills/MCP/system-prompt, and never anyone else's — including across logout/login cycles. The server is reached over Tailscale (no public-internet attack surface), and OpenHands' own GitHub OAuth login is what proves who you are. See §3.6 for the auth setup and §5.3 for the small patch that wires OAuth into OSS OpenHands.

---

## 2. Why this stack — what OpenHands gives us for free

When we recon'd the OpenHands codebase (`All-Hands-AI/OpenHands` on GitHub, MIT licensed), we found that **80% of the features in your wish-list already exist as REST endpoints**. The web UI just doesn't expose all of them well on mobile. The Flutter app's job is to be a better client over the same API, not to rebuild the server.

What's already there, ready to call:

| Feature you asked for | Already in OpenHands? | Endpoint / Mechanism |
|---|---|---|
| Point LLM at custom OpenAI-compatible URL | ✅ Yes | `POST /api/v1/settings` with `agent_settings_diff.llm.base_url` + `model` |
| Multiple LLM profiles, switch between them | ✅ Yes | `/api/v1/settings/profiles` (list/save/delete/activate/rename) |
| Switch model mid-conversation, no restart | ✅ Yes | `POST /api/v1/app-conversations/{id}/switch_profile` |
| Global user-level skills/rules | ✅ Yes | Files in `~/.openhands/microagents/*.md` |
| Per-project skills/rules | ✅ Yes | Files in `<repo>/.openhands/microagents/*.md` (auto-loaded per conversation) |
| Multiple conversations per project | ✅ Yes | `POST /api/v1/app-conversations` (each one gets its own sandbox or shares) |
| Multiple projects open at once | ✅ Yes | Independent sandboxes, each runs its own Docker container |
| Queue prompts while agent is busy / offline | ✅ Yes | `POST /api/v1/conversations/{id}/pending-messages` (max 10) |
| Agent keeps working when you close the app | ✅ Yes | Sandboxes are server-side Docker; phone closing doesn't kill them |
| Conversation history + search | ✅ Yes | `GET /api/v1/app-conversations/search?title__contains=...` |
| Git pull/push/PR creation | ✅ Yes | MCP tools `create_pr` / `create_mr` etc. + agent runs `git` in sandbox |
| Repo cloned to disk for the agent | ✅ Yes | Sandbox auto-clones repo into `/workspace/project/<repo>` on conversation start |
| File context references | ⚠️ Partial | Backend reads files via `/file` endpoint; frontend `@file` UI is ours to build |
| **Global system-prompt prefix** | ⚠️ Half | `system_message_suffix` exists per-conversation; we'll add a profile-level "always inject this" field |
| Image attachments in chat | ✅ Yes | `ImageContent` is a first-class message type |
| File attachments | ✅ Yes | Sandbox file-upload endpoint via agent_server |
| Voice input | ❌ No | Phone-side only (speech-to-text → fill the text field) |
| `@file` autocomplete | ❌ No | We build this client-side (lists files via sandbox FS API, renders chips) |

**What this means:** the Flutter app is mostly a thin (but well-designed) REST client + a few quality-of-life features layered on top. We are **not forking OpenHands**. We deploy stock OpenHands on the server, then build a Flutter app that talks to its REST API. The only server-side patches we need are:

1. Add a `system_prompt_global` field to user settings (so it's applied to every new conversation automatically). This is a ~30-line patch to `settings_models.py` + a hook in `app_conversation_service.py` to merge it into `system_message_suffix` on start.
2. Optional: a `POST /api/v1/conversations/{id}/files/upload-and-reference` helper that takes a binary, drops it in the sandbox workspace, and returns a path the chat can reference. (Otherwise the agent_server's existing file upload endpoint works fine.)

Everything else: pure Flutter work.

---

## 3. Server install — putting OpenHands on the same box as AI2

OpenHands runs as a single Docker container that itself launches Docker sandbox containers (dind-style via the host's Docker socket). It needs to live on a host with:

- Docker daemon (already on the Windows box for other reasons, and WSL2 has it too)
- A persistent volume for state (`~/.openhands-state` by default)
- Network reachability from the phone (Tailscale handles this)

### 3.1 Host choice

Install on the **WSL Ubuntu 24.04** distro that already runs the AI2 bridge, **not** on Windows directly. Reasons:

1. Docker-in-WSL is the smoother path (Docker Desktop on Windows is fine but adds a layer).
2. The AI2 bridge socket files and OpenHands can share the same `claude` UID home dir for easier file-sharing if we ever want it.
3. systemd user services are already wired up in this WSL — drop another unit in alongside `claudepty-*`.

But: OpenHands needs Docker, and the WSL distro currently doesn't have it installed for the `claude` user. Step 1 of the install is provisioning that.

### 3.2 Install steps (do these in order)

```bash
# All commands run from inside WSL as user `claude`:
# (Get there from Mac via:
#   sshpass -p 'Saigon123' ssh MVRAdmin@100.74.102.102
#   wsl -d Ubuntu-24.04 --user claude  )

# 1) Install Docker Engine if not present
curl -fsSL https://get.docker.com | sudo sh
sudo usermod -aG docker claude
# Log out + back in for group to apply, or `newgrp docker`

# 2) Verify
docker run --rm hello-world

# 3) Pull OpenHands runtime + app images (large, ~3–5 GB)
docker pull docker.all-hands.dev/all-hands-ai/runtime:latest
docker pull docker.all-hands.dev/all-hands-ai/openhands:latest

# 4) Create the persistent state dir
mkdir -p /home/claude/openhands-state

# 5) First-run smoke test (foreground, ctrl-C to stop)
docker run -it --rm --pull=always \
    -e SANDBOX_RUNTIME_CONTAINER_IMAGE=docker.all-hands.dev/all-hands-ai/runtime:latest \
    -e LOG_ALL_EVENTS=true \
    -v /var/run/docker.sock:/var/run/docker.sock \
    -v /home/claude/openhands-state:/.openhands-state \
    -p 127.0.0.1:3000:3000 \
    --add-host host.docker.internal:host-gateway \
    --name openhands-app \
    docker.all-hands.dev/all-hands-ai/openhands:latest

# 6) From the Mac, tunnel port 3000 over SSH and hit http://localhost:3000
#    Confirm the welcome screen loads. Then ctrl-C the container.
```

### 3.3 systemd user service (long-running)

Drop this at `~/.config/systemd/user/openhands-app.service`:

```ini
[Unit]
Description=OpenHands self-hosted app server
After=docker.service network-online.target
Requires=docker.service

[Service]
Type=simple
Restart=always
RestartSec=5
ExecStartPre=-/usr/bin/docker rm -f openhands-app
ExecStart=/usr/bin/docker run --rm --name openhands-app \
    -e SANDBOX_RUNTIME_CONTAINER_IMAGE=docker.all-hands.dev/all-hands-ai/runtime:latest \
    -e LOG_ALL_EVENTS=true \
    -e SERVE_FRONTEND=true \
    -v /var/run/docker.sock:/var/run/docker.sock \
    -v /home/claude/openhands-state:/.openhands-state \
    -p 0.0.0.0:3000:3000 \
    --add-host host.docker.internal:host-gateway \
    docker.all-hands.dev/all-hands-ai/openhands:latest
ExecStop=/usr/bin/docker stop openhands-app

[Install]
WantedBy=default.target
```

Enable it:

```bash
systemctl --user daemon-reload
systemctl --user enable --now openhands-app
systemctl --user status openhands-app
journalctl --user -u openhands-app -f --no-pager
```

### 3.4 Expose it publicly via nginx (same pattern as AI2)

The AI2 bridge already runs nginx on Windows for TLS termination at `ai2.jeltechsolutions.com`. Add a second hostname for OpenHands so the phone can reach it without VPN:

1. **DNS:** Add `oh.jeltechsolutions.com` → same Tailscale IP `100.74.102.102` (or public IP if you're not using Tailscale on the phone — but Tailscale is the safer call for personal use).
2. **TLS cert:** Add `oh.jeltechsolutions.com` to the existing Let's Encrypt cert (win-acme can SAN it on next renewal).
3. **nginx server block** in `C:\nginx\conf\nginx.conf`:

```nginx
server {
    listen 443 ssl http2;
    server_name oh.jeltechsolutions.com;

    ssl_certificate     C:/letsencrypt/oh.crt;
    ssl_certificate_key C:/letsencrypt/oh.key;

    # OpenHands serves a React frontend AND the API on the same port.
    # WebSocket upgrade is required for the event stream.
    location / {
        proxy_pass http://127.0.0.1:3000;
        proxy_http_version 1.1;
        proxy_set_header Upgrade $http_upgrade;
        proxy_set_header Connection "upgrade";
        proxy_set_header Host $host;
        proxy_set_header X-Real-IP $remote_addr;
        proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto $scheme;
        proxy_read_timeout 600s;   # long-running agent streams
        proxy_send_timeout 600s;
        client_max_body_size 50M;  # image attachments
    }
}
```

4. **netsh portproxy** (Windows side, persists across reboots):

```powershell
netsh interface portproxy add v4tov4 listenport=3000 listenaddress=0.0.0.0 connectport=3000 connectaddress=<WSL_IP>
```

The `<WSL_IP>` changes on every WSL restart, but `KeepWSLAlive` keeps WSL up. If it ever does change, re-run the portproxy line.

### 3.5 Point OpenHands at AI2 (the magic connector)

Inside the OpenHands web UI (one-time setup):

1. Open `https://oh.jeltechsolutions.com`
2. Settings → LLM → Advanced
3. **Custom Model**: `openai/cp/claude-opus-4-7` (the `openai/` prefix tells LiteLLM "this is an OpenAI-compatible endpoint, not the OpenAI service itself")
4. **Base URL**: `https://ai2.jeltechsolutions.com/v1`
5. **API Key**: the bootstrap key from the AI2 admin GUI's "API Keys" panel
6. Save.

Then create profiles for sonnet and haiku the same way (`openai/cp/claude-sonnet-4-7`, `openai/cp/claude-haiku-4-5`). The Flutter app will let you switch between these mid-conversation via `POST /api/v1/app-conversations/{id}/switch_profile`.

### 3.6 Multi-user auth — GitHub OAuth (so I can't see my brother's projects and he can't see mine)

**What stock OpenHands (OSS) gives us:** the storage layer is *already* namespaced by `user_id` everywhere — conversations land in `~/.openhands-state/users/{user_id}/v1_conversations/...`, profiles, skills, MCP config, and settings all key off the same `user_id`. So per-user isolation is a server-side reality the moment we can answer one question: **"who is the current user?"**

**What stock OpenHands does NOT give us:** the OSS distribution ships with the auth strategy set to `None` (one anonymous user, all requests share a `user_id` of `default` or empty). Real multi-user auth (`SaasUserAuth` etc.) is in the `enterprise/` directory and not part of the OSS image. So we add a small auth provider — see §5.3 for the patch.

**The model we're shipping:**

| Concern | How it works |
|---|---|
| Identity | GitHub OAuth. `user_id = "github:<numeric_user_id>"` (numeric, not username — usernames can be renamed; numeric IDs are immutable). |
| Login surface | An OpenHands route `/auth/github/login` redirects to GitHub OAuth. On callback the server mints a signed JWT containing `{ sub: "github:<id>", login: "<handle>", iat, exp }` and returns it to the app. |
| Token storage on device | `flutter_secure_storage` (Keychain on iOS, EncryptedSharedPreferences on Android). One JWT per signed-in user. |
| Token storage on server | The OAuth access token is stored per-user in `~/.openhands-state/users/{user_id}/provider_tokens.json` (already how stock OpenHands stores GitHub PATs — we're just populating it via OAuth instead of paste). |
| Data isolation | Automatic. Every request handler reads `user_id` from the validated JWT and OpenHands' existing storage layer namespaces accordingly. We don't add filters — they already exist. |
| Repo visibility | GitHub OAuth scope `repo` (private repos) + `read:org` (org membership). Each user's `/git/repositories/search` only returns repos visible to *their* OAuth token. Different users → different repo lists. |
| Sandbox isolation | Each sandbox is owned by `user_id`. The sandbox-lookup query in `app_conversation_service` already filters by `user_id`. Two users running chats on the same repo get two separate Docker containers. |
| Cross-session persistence | Logout just drops the local JWT — server-side data is untouched. Next login (same GitHub account → same `user_id`) → you see all your previous chats. My brother logging in on the same physical phone (after I log out) sees *his* chats, not mine. |
| Who can sign in | A short allow-list in server env: `OPENHANDS_ALLOWED_GITHUB_LOGINS=bigsms,brotherhandle`. Anyone else, including random people who somehow reach the Tailscale IP, hits a 403 even with a valid GitHub login. **This is the firewall around "small group" vs "public SaaS".** |
| Public exposure | None. The whole server sits behind Tailscale at `oh.jeltechsolutions.com` resolved to `100.74.102.102`. Only Tailscale-authed devices can even reach the OAuth login endpoint. |

**GitHub OAuth App setup (one-time, ~5 min):**

1. github.com → Settings → Developer settings → OAuth Apps → **New OAuth App**
2. Application name: `PocketHands (oh.jeltechsolutions.com)`
3. Homepage URL: `https://oh.jeltechsolutions.com`
4. Authorization callback URL: `https://oh.jeltechsolutions.com/auth/github/callback`
5. Save → copy the **Client ID** and generate a **Client Secret**.
6. Put both into the OpenHands container env (systemd unit `Environment=` lines, see §3.3 — add three):

```ini
Environment=GITHUB_OAUTH_CLIENT_ID=Iv1.xxxxxxxxxxxxxxxx
Environment=GITHUB_OAUTH_CLIENT_SECRET=xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx
Environment=OPENHANDS_JWT_SECRET=<openssl rand -hex 64>
Environment=OPENHANDS_ALLOWED_GITHUB_LOGINS=bigsms,<brothers_github_handle>
```

7. `systemctl --user daemon-reload && systemctl --user restart openhands-app`.

**Phone-side OAuth flow (Flutter, see §7.4-onboarding & §5.3 for backend):**

- User taps "Sign in with GitHub" in the onboarding wizard.
- App opens `https://oh.jeltechsolutions.com/auth/github/login?redirect=oh://auth/callback` in a `flutter_web_auth_2` ASWebAuthenticationSession / Custom Tab.
- GitHub OAuth happens. Server callback validates the GitHub user against the allow-list, mints the JWT, redirects to `oh://auth/callback?token=<jwt>`.
- App captures the token from the deep-link return, stores it in `flutter_secure_storage` keyed by `account.<jwt.sub>`, sets the active account.
- All subsequent API requests carry `Authorization: Bearer <jwt>`.

**Multiple accounts on one phone:** The app supports more than one signed-in account (handy for me to have a personal GitHub + a work GitHub). Settings → Server → Accounts shows a list; tapping one switches active account → app reloads against that user's data. Sign-out drops only that account's local JWT.

---

## 4. The OpenHands REST API — the contract the Flutter app builds against

Everything below is verified against the OpenHands source tree at HEAD of `main` (cloned to `/tmp/openhands` during the recon pass for this plan). All paths are prefixed `/api/v1/` unless noted. Auth is a JWT in the `Authorization: Bearer <token>` header, obtained from the **GitHub OAuth login flow** described in §3.6 / §5.3 / §7.4-onboarding. The token encodes the GitHub user ID, and every request is automatically scoped to that user's data by OpenHands' built-in `user_id` storage namespacing (`users/{user_id}/v1_conversations/...` on disk). Two different signed-in users on the same server cannot see each other's conversations, profiles, skills, MCP servers, or system prompt — that isolation is a property of the server, not the app.

### 4.1 Settings & profiles (the "LLM advanced" panel)

| Method | Path | Purpose | Notes |
|---|---|---|---|
| GET | `/settings` | Load all user settings (LLM config, provider tokens, disabled skills, etc.) | Returns `GETSettingsModel`. API keys are returned as `*_set: bool`, never the raw value. |
| POST | `/settings` | Update settings (partial diff supported) | Use `agent_settings_diff.llm = { model, base_url, api_key }` to change the default LLM. |
| GET | `/settings/agent-schema` | JSON schema for agent settings | Useful for building dynamic settings UIs. Optional. |
| GET | `/settings/profiles` | List saved LLM profiles | Returns name, model, base_url, api_key_set per profile + `active_profile`. |
| GET | `/settings/profiles/{name}` | Get one profile's full config | api_key is always null in response; check `api_key_set` for presence. |
| POST | `/settings/profiles/{name}` | Create or update a profile | Body: `{ "llm": { "model": "...", "base_url": "...", "api_key": "..." } }`. Omit `api_key` to preserve existing. |
| DELETE | `/settings/profiles/{name}` | Remove a profile | Idempotent. |
| POST | `/settings/profiles/{name}/activate` | Set this profile as the global default | Used at conversation start. Mid-conversation swap uses the conversation-scoped endpoint below. |
| POST | `/settings/profiles/{name}/rename` | Rename | Body: `{ "new_name": "..." }`. |

### 4.2 Conversations (the chat sessions)

| Method | Path | Purpose | Notes |
|---|---|---|---|
| POST | `/app-conversations` | **Start a new chat.** Returns an `AppConversationStartTask` (sandbox boot is async). | Body includes `selected_repository`, `selected_branch`, `git_provider`, `initial_message`, `llm_model`, `system_message_suffix` (per-conversation system prompt), `parent_conversation_id` (for sub-conversations), `secrets`. |
| POST | `/app-conversations/stream-start` | Same, but streams progress as the sandbox boots | Use this on the phone so the user sees "Waiting for sandbox… Cloning repo… Ready". |
| GET | `/app-conversations/search` | **List/search chats.** | Filters: `title__contains`, `created_at__gte`, `sandbox_id__eq`, `include_sub_conversations`, page/limit. **This is your history search.** |
| GET | `/app-conversations/count` | Count matching | For pagination UI. |
| GET | `/app-conversations?ids=[uuid,...]` | Batch fetch by IDs | Up to 99 at a time. |
| PATCH | `/app-conversations/{id}` | Update title, public flag, repo, branch | Use for "rename this chat" UX. |
| DELETE | `/app-conversations/{id}` | Delete conversation + sandbox (if no other convs use it) | Async sandbox teardown. |
| POST | `/app-conversations/{id}/send-message` | **Send a follow-up message to a running chat.** | Body: `{ "role": "user", "content": [{type:"text", text:"..."}, {type:"image", image_url:"..."}], "run": true }`. Returns immediately; agent works async; events appear via the event stream. |
| POST | `/app-conversations/{id}/switch_profile` | **Hot-swap the LLM mid-conversation.** | Body: `{ "profile_name": "haiku" }`. No conversation restart. Used for your "I'm 3 messages in, drop me to haiku for the rest" feature. |
| GET | `/app-conversations/{id}/skills` | List all skills loaded for this conversation | Includes global, user, org, and repo-level. Use for "which rules are active right now?" UI. |
| GET | `/app-conversations/{id}/hooks` | List hooks loaded from `.openhands/hooks.json` in the repo | For future power-user UI. |
| GET | `/app-conversations/{id}/file?file_path=...` | Read a file from the sandbox workspace | Used by the `@file` mention UI to fetch the actual file content for context. |
| GET | `/app-conversations/{id}/download` | Download full chat trajectory as a zip | "Export this chat" button. |

### 4.3 Events (the agent's output stream)

OpenHands does **not** push WebSocket events to the app_server layer — instead, events are written to per-conversation storage and the frontend polls or subscribes to the agent-server's own WebSocket. For the Flutter app, two clean options:

- **Option A (recommended for v1): REST polling** at `GET /api/v1/conversation/{id}/events/search?timestamp__gte=<last>&sort_order=TIMESTAMP&limit=100`. Poll every 1–2s while the user is on the chat screen, every 10s when backgrounded but the chat is "active", stop polling for paused conversations. This is dead simple and survives network blips trivially.
- **Option B (later, if A feels laggy): Direct WebSocket to the agent_server** using the `conversation_url` and `session_api_key` returned by `GET /app-conversations/{id}`. More efficient but more code (reconnects, ordering, dedup). Save this for v2.

Event kinds (relevant ones, from `EventKind` enum):
- `message` — user or assistant chat message
- `action` — agent tool call (run_command, edit_file, etc.)
- `observation` — result of the tool call
- `agent_state_change` — status moves (running, awaiting_user_input, finished, error)
- `metrics` — token usage update

The phone UI renders `message` prominently, `action`/`observation` as collapsible "thinking" blocks (like Cursor's), and watches `agent_state_change` to swap the status pill.

### 4.4 Pending messages (the prompt queue)

| Method | Path | Purpose | Notes |
|---|---|---|---|
| POST | `/conversations/{conversation_id}/pending-messages` | **Queue a message for later delivery.** | Body: `{ "role":"user", "content":[{type:"text", text:"..."}] }`. Max 10 queued per conversation (429 if exceeded). |

This is exactly the queue feature you asked for. Behaviour:

- Works even when the conversation is still spinning up (use the task ID `task-<uuid>` as `conversation_id`).
- Works when the agent is mid-turn — messages drain to it the moment it returns to `awaiting_user_input`.
- Persists across server restarts (stored in the DB).
- The Flutter app shows queued items as ghost bubbles below the input field with a "swipe to remove" gesture.

### 4.5 Sandboxes (the per-project / per-conversation containers)

| Method | Path | Purpose |
|---|---|---|
| GET | `/sandboxes/search` | List running sandboxes (handy "what's running?" page) |
| POST | `/sandboxes/{id}/pause` | Pause without deleting (saves resources) |
| POST | `/sandboxes/{id}/resume` | Resume a paused sandbox before sending a message |
| DELETE | `/sandboxes/{id}` | Tear down |

The Flutter app uses pause/resume aggressively: pause when a chat is idle for 15+ minutes, auto-resume on the user's next message in that chat. Saves RAM on the WSL box (Docker containers are not free).

### 4.6 Git

| Method | Path | Purpose |
|---|---|---|
| GET | `/git/installations/search?provider=github` | List your GitHub app installations / orgs |
| GET | `/git/repositories/search?provider=github&query=...` | Search/list your repos |
| GET | `/git/branches/search?provider=github&repository=owner/repo&query=...` | Search branches in a repo |
| GET | `/git/suggested-tasks/search` | "What should I work on?" — assigned issues + your open PRs |

These power the **"Pick a project" sheet**. The actual `git pull` / `git push` happen **inside the sandbox** when the agent runs `git` commands — we don't expose explicit pull/push REST endpoints from the app layer (and we don't need to: the agent does it natively, and the MCP `create_pr` tool wraps PR creation cleanly).

The user-facing "Pull" / "Push" / "Fork" quick-action buttons in the Flutter app just send a templated user message like `"Pull the latest from main and rebase my branch on top"` and the agent does the rest. This is how the OpenHands web UI does it too.

### 4.7 Skills (rules)

| Method | Path | Purpose |
|---|---|---|
| GET | `/skills/search` | List global + user-level skills available system-wide |
| GET | `/app-conversations/{id}/skills` | List ALL skills active for a specific conversation (global + user + repo + sub-repo) |

Skills live in markdown files with YAML frontmatter:

```
~/.openhands/microagents/         ← user-global (applies to every project)
<repo>/.openhands/microagents/    ← per-repo (auto-loaded for that repo's conversations)
```

The skill loader auto-discovers and merges these at conversation start. **You don't need to manage skill registration — just drop a `.md` file in the right folder.** The Flutter app's "Rules" tab is just a file-list editor backed by these directories (we'll need a tiny server-side helper endpoint to read/write the user-global dir; the per-repo skills are edited via the agent itself or via git as files).

There is no concept of "loose a project rule on reload" because rules ARE files in the repo. Pull the repo → rules come with it. This is much better than a DB-backed rules system.

### 4.8 MCP (tools the agent can call)

OpenHands ships with a built-in MCP server at `/api/v1/mcp/` exposing PR/MR creation tools. To add **your own MCP servers**:

- **Global / user-wide:** `POST /api/v1/settings` with `agent_settings_diff.mcp_config = { servers: [{ name, command, args, env }, ...] }`.
- **Per-project:** drop a `.openhands/mcp.json` in the repo root. Auto-loaded.

Same dual-scope as skills. Same "edit the file, commit it, done" semantics for per-project.

---

## 5. Server-side patches we need (small, well-contained)

Two patches. Both fork-friendly and we keep them in a `patches/` folder so re-applying after upstream updates is mechanical.

### 5.1 Global system prompt prefix (the "always inject this" feature)

**Goal:** A textarea in the app's Settings page whose contents are prepended to every new conversation's system message, across every project, automatically.

**Where it lives:** A new optional field `global_system_prompt: str | None` on the `Settings` model.

**File:** `openhands/app_server/settings/settings_models.py`

```python
class Settings(BaseModel):
    # ... existing fields ...
    global_system_prompt: str | None = Field(
        default=None,
        max_length=10_000,
        description=(
            "User-defined system prompt prefix applied to every conversation. "
            "Prepended to the conversation's own system_message_suffix if set."
        ),
    )
```

**Hook point:** `openhands/app_server/app_conversation/app_conversation_service_base.py`, in `start_app_conversation` — right before the request is forwarded to the agent_server, merge:

```python
user_settings = await get_user_settings(...)
prefix = (user_settings.global_system_prompt or "").strip()
existing = (start_request.system_message_suffix or "").strip()
if prefix:
    start_request.system_message_suffix = (
        f"{prefix}\n\n{existing}" if existing else prefix
    )
```

**Done.** No new endpoint needed — it's part of the existing `POST /api/v1/settings` payload via the deep-merge mechanism.

### 5.2 User-global skills CRUD (optional but recommended)

The web UI assumes you SSH in to edit `~/.openhands/microagents/*.md`. On a phone, that's not great. Add three thin endpoints under `/api/v1/user-skills/`:

| Method | Path | Body / Response |
|---|---|---|
| GET | `/user-skills` | `[{ name, content, triggers }]` — list files in `~/.openhands/microagents/` |
| PUT | `/user-skills/{name}` | Body: `{ content: "..." }` — write file (name is sanitized, `.md` appended) |
| DELETE | `/user-skills/{name}` | Remove file |

~80 lines of new code, single new router file `user_skills_router.py`, register in `v1_router.py`. **This patch is optional for v1 — for v1 we can ship and SSH for skill edits, or use the agent itself to write the file ("create a new skill that says X"). Add this patch in v2.**

### 5.3 GitHub OAuth login provider (the multi-user patch)

**Goal:** Replace OpenHands' OSS "no auth, single shared user" default with real GitHub-OAuth-backed multi-user auth, so two people on one server are completely isolated. See §3.6 for the user-facing model — this is the server-side implementation.

**Why a patch:** Stock OSS OpenHands' `OPENHANDS_AUTH_STRATEGY=None` mounts every request as the same anonymous user. The full enterprise `SaasUserAuth` class is not in the OSS image. We need a middle ground: a single-file `GitHubOAuthUserAuth` provider that's small enough to maintain ourselves and slots into the existing UserAuth interface.

**Files:**

1. **`openhands/server/auth/github_oauth_user_auth.py` (~150 lines, new):**
   - `/auth/github/login` endpoint → 302 to `https://github.com/login/oauth/authorize?client_id=...&scope=repo,read:org&state=<csrf>&redirect_uri=...`
   - `/auth/github/callback` endpoint → exchange code for access token → `GET https://api.github.com/user` → check `login` against `OPENHANDS_ALLOWED_GITHUB_LOGINS` (403 if not in list) → mint JWT signed with `OPENHANDS_JWT_SECRET` (HS256, 30-day expiry) → write `provider_tokens.json` for that `user_id` so the existing GitHub MCP/git integration works → redirect to `?token=<jwt>` on whatever `redirect` URL the client provided (must match an allow-listed scheme, e.g. `oh://`).
   - `GitHubOAuthUserAuth.from_request(request)` → validate `Authorization: Bearer <jwt>` → return `UserContext` with `user_id = "github:<numeric_id>"`. 401 on missing / expired / invalid signature.

2. **`openhands/server/dependencies.py` (~5-line change):** if `OPENHANDS_AUTH_STRATEGY=github_oauth`, wire `GitHubOAuthUserAuth` as the active `UserAuth` provider.

3. **`openhands/server/routes/auth_router.py` (new, ~20 lines):** mount the two `/auth/github/*` endpoints. Register in `app.py` outside the `/api/v1` prefix so they're reachable pre-auth.

4. **`openhands/storage/locations.py` (no change required — already namespaces by `user_id`).**

**Env required (see §3.6 for systemd unit changes):**
- `GITHUB_OAUTH_CLIENT_ID`
- `GITHUB_OAUTH_CLIENT_SECRET`
- `OPENHANDS_JWT_SECRET` (32+ bytes, `openssl rand -hex 64`)
- `OPENHANDS_ALLOWED_GITHUB_LOGINS` (comma-separated allow-list)
- `OPENHANDS_AUTH_STRATEGY=github_oauth`

**What this gives us automatically (because OpenHands already does the work):**
- Per-user `~/.openhands-state/users/github:<id>/...` directories — chats, profiles, skills, MCP, system prompt, ALL of it isolated.
- Sandbox ownership: `app_conversation_service` already filters by `user_id` when listing or attaching to sandboxes; two users on the same repo get two distinct containers.
- Git provider tokens: the `repo`-scoped OAuth token we stored becomes the agent's credential for `git clone` / `git push` / `create_pr`. My brother's commits get pushed as him; mine as me.

**What it doesn't give us (deliberately out of scope for v1):**
- Refresh tokens. 30-day JWT, then re-auth. Acceptable for personal use.
- Account deletion / GDPR flows. Not relevant at 2-5 users.
- Per-user resource quotas. If someone fills the disk we'll know in person.

**Total patch size:** ~200 lines of new code in 3 new files + a 5-line config wire-up. All living in `patches/` so we can mechanically re-apply after upstream OpenHands updates.

---

## 6. Flutter app architecture

### 6.1 Tech choices

- **Flutter 3.x** stable channel.
- **State management:** Riverpod 2 (annotations + code-gen). Simpler than Bloc for an app this size.
- **Networking:** `dio` for REST, `web_socket_channel` for the optional WS upgrade later.
- **Local storage:** `drift` (SQLite) for chat history cache + offline queued messages; `flutter_secure_storage` for the JWT + base URL.
- **Markdown rendering:** `flutter_markdown` with custom builders for code blocks (use `flutter_highlight`).
- **Image / file picker:** `image_picker` + `file_picker`.
- **Speech-to-text:** `speech_to_text` (handles iOS/Android nicely).
- **Push notifications:** Firebase Cloud Messaging for "your agent finished" toasts (set up a server-side hook in OpenHands' `SessionEnd` hook to POST to FCM with the user's device token).
- **Theme:** Material 3 with a custom dark scheme (dark by default; this is a developer tool, not a wellness app).

### 6.2 Project layout

```
lib/
├── main.dart
├── app.dart                          ← MaterialApp + routing
├── core/
│   ├── api/
│   │   ├── api_client.dart           ← Dio with auth interceptor + retry
│   │   ├── endpoints.dart            ← Centralized URL builders
│   │   └── models/                   ← Generated from OpenHands OpenAPI schema
│   ├── auth/
│   │   ├── auth_service.dart         ← JWT load/store/refresh
│   │   └── server_config.dart        ← Base URL + connection test
│   ├── theme/
│   └── widgets/                      ← Shared (LoadingPill, ErrorBanner, etc.)
├── features/
│   ├── home/                         ← Landing: recent chats + quick-start
│   ├── projects/                     ← Pick repo, list branches
│   ├── conversations/
│   │   ├── chat/                     ← The main chat screen
│   │   ├── chat_list/                ← Per-project chat list
│   │   ├── input/                    ← Composer (text, mic, attach, @file)
│   │   └── event_stream/             ← Polling logic + event renderers
│   ├── settings/
│   │   ├── llm_profiles/             ← Profile list + edit + activate
│   │   ├── system_prompt/            ← Global prefix textarea
│   │   ├── rules/                    ← Skills CRUD (global) + per-repo viewer
│   │   ├── mcp/                      ← MCP server list
│   │   └── server/                   ← Base URL + JWT setup
│   ├── history/                      ← Search across all conversations
│   └── active_runs/                  ← "Background tab" — all running chats with badges
└── services/
    ├── push_notifications.dart
    ├── voice_input.dart
    └── file_attachments.dart
```

### 6.3 Routing (go_router)

```
/                                     → HomeScreen (recent chats + suggested tasks)
/projects                             → ProjectListScreen
/projects/:repo                       → ProjectDetailScreen (chats for this repo)
/projects/:repo/chat/new              → NewChatScreen
/conversations/:id                    → ChatScreen
/conversations                        → ChatHistorySearchScreen
/active                               → ActiveRunsScreen (multi-tab "what's running")
/settings                             → SettingsScreen (tabbed)
/settings/profiles/:name              → ProfileEditScreen
/settings/rules                       → RulesScreen (global + repo tabs)
/settings/server                      → ServerConfigScreen (base URL, JWT, test)
```

Deep links: `oh://conversations/<id>` from push notifications opens the chat directly.

---

## 7. Screen-by-screen UX spec

### 7.1 Home screen

- **Top app bar:** "PocketHands", server status pill (green/red dot, taps to ServerConfigScreen).
- **Active runs banner** (only if > 0 active): horizontal scroll of running chats with progress spinners; tap to jump in.
- **Recent chats** (last 10, across all projects): chat title, project chip, model badge, status pill, last message snippet.
- **FAB:** "New chat" — opens project picker.
- **Side drawer:** Projects, History, Active runs, Settings, Sign out.

### 7.2 Projects screen

- Search bar (proxies to `/git/repositories/search`).
- Recently-used projects at the top.
- Tap a project → ProjectDetailScreen.
- Per-row quick action: "Start chat" (goes to NewChatScreen with this repo preselected).

### 7.3 Project detail screen

- Project name + branch dropdown (proxies to `/git/branches/search`).
- **Tabs:** Chats | Files (read-only browser) | Rules (this project's `.openhands/microagents/`) | MCP (this project's `.openhands/mcp.json`).
- "Chats" tab lists all conversations filtered by `selected_repository = <repo>`. Each shows: title, model, status (running/idle/paused/done), last update, queued-message count badge.
- FAB: "New chat in this project" — model picker pre-filled with default profile, optional initial prompt textfield, "Send" → creates conversation, navigates to ChatScreen.

### 7.4 Chat screen (the main one — designed for mobile)

**Layout (top to bottom):**

1. **App bar** (compact):
   - Back arrow
   - Chat title (tap to rename)
   - **Model badge** (tap to swap profile mid-conversation — bottom sheet of saved profiles)
   - Overflow menu: Pause sandbox, Resume sandbox, Export trajectory, Delete

2. **Status strip** (thin, animated):
   - `Idle` (grey) / `Running` (animated dots) / `Awaiting input` (amber) / `Error` (red) / `Paused` (grey)

3. **Message list** (scrollable, takes most of the screen):
   - User bubbles right-aligned, brand colour
   - Assistant bubbles left-aligned, neutral
   - Tool calls render as collapsible cards with monospace headers ("📁 Edit: src/foo.ts")
   - Long code blocks have a "copy" and "open in full screen" button
   - Image attachments inline
   - Auto-scroll to bottom unless user has scrolled up (then show a "↓ N new messages" pill)

4. **Pending messages bar** (only if > 0):
   - Horizontal scroll of queued bubbles with × buttons
   - "3 queued — agent is busy"

5. **Composer** (sticky bottom):
   - **+** button (left) → bottom sheet: Photo from camera / Photo from library / File from device / **@file from repo** (opens file picker that fetches the sandbox FS tree)
   - **Text field** (multi-line, expands up to ~5 lines, then scrolls internally)
     - Detects `@` and shows file autocomplete overlay (fetches via `/conversation/{id}/file?file_path=<dir>` listing endpoint; converts selected file to a chip in the input)
     - Detects `#` for past message references (future, v2)
   - **🎤 Mic** button (right of text field) → hold to record, releases to transcribe via `speech_to_text` and insert into the text field
   - **▶ Send** button (right) → if agent is idle, sends immediately; if agent is running, queues to `pending-messages`

**Critical behaviour:**

- **Locking the phone does not stop the agent.** The agent runs in the server-side Docker sandbox. The app's polling loop is the only thing that pauses; it resumes on app foreground and catches up by querying events newer than the last seen timestamp.
- **Background polling:** When the app is backgrounded with a running conversation, a lightweight isolate polls every 30s and shows a notification when status changes to `awaiting_input` or `error` or when the agent stops with new content. (FCM push notifications are the real solution here — fire them from a server-side `Stop` hook.)
- **Swipe right on a chat** in the chat list → archive (deletes server-side).
- **Long-press a message bubble** → Copy / Quote in reply / Regenerate from here.

### 7.5 Active runs screen ("background tab")

This is the killer feature for multi-tasking.

- A list (or 2-column grid on tablets) of every conversation whose status is `running` or `awaiting_input`.
- Each tile: project name, chat title, model, status, last activity, **live token counter ticking up**, "Open" button.
- Tap → ChatScreen for that conversation.
- Pull-to-refresh re-queries `/app-conversations/search?status__in=running,awaiting_input`.
- Empty state: "Nothing running. Start a chat to keep your fingers warm."

This is how you check on a 4-projects × 6-chats fan-out at a glance. You never lose track of what's running.

### 7.6 Chat history search screen

- Top search field (proxies to `/app-conversations/search?title__contains=<q>`).
- Filter chips: Project, Model, Date range, Status.
- Results: chat title, project, last activity, first user message snippet.
- Tap → ChatScreen.

This is your "Cursor-style chat search" requirement.

### 7.7 Settings screen (tabbed)

**Tabs:** Profiles | System prompt | Rules | MCP | Server | About

#### Profiles tab
- List of saved profiles with model badge and `★ active` star.
- "+" → Create profile form: Name, Model (free text, autocomplete from `/v1/models` of the configured base_url), Base URL, API Key, "Test connection" button.
- Tap row → edit. Long-press → rename / delete.
- Default base URL pre-filled with `https://ai2.jeltechsolutions.com/v1` so adding our AI2 profiles is one-tap.

#### System prompt tab
- Single big textarea, monospace, line-numbered.
- "Empty by default — leave blank to skip" subtitle.
- Save button (calls `POST /settings` with `global_system_prompt` field). Auto-saves on blur after 1s debounce.

#### Rules tab (skills)
- Sub-tabs: **Global** (user-level, `~/.openhands/microagents/`) | **Project** (read-only viewer for the currently selected project's `.openhands/microagents/`).
- Global tab: list of rules with name and trigger preview. "+" → create new with name + content + optional trigger keywords. Edit / delete on tap / long-press.
- Project tab: read-only list (rules live in the repo; agent edits them via PRs).
- Each rule preview is rendered markdown with collapse/expand.

#### MCP tab
- Similar dual-tab. Global = user setting via `agent_settings_diff.mcp_config`. Project = read-only viewer of `.openhands/mcp.json`.
- Add/edit server: Name, Command, Args, Env vars, "Test" button (calls the MCP server's `tools/list` and shows the result).

#### Server tab
- **Base URL** (default `https://oh.jeltechsolutions.com`).
- **Accounts list** — every GitHub account ever signed in on this device. Each row shows the avatar (cached from `https://avatars.githubusercontent.com/u/<numeric_id>`), the GitHub handle, the `user_id`, and a green dot if it's the active account. Tap a row to switch accounts (app reloads against that user's data instantly; no re-OAuth needed unless the JWT has expired). Long-press → **Sign out of this account** (drops only that account's local JWT — server-side data is untouched, signing back in restores everything). Plus a row at the bottom: **"+ Sign in with another GitHub account"**.
- **"Test connection"** button → hits `/api/v1/web-client/config` (unauthenticated) to verify the server is reachable, then `/api/v1/settings` (authenticated as the active account) to verify the JWT is still valid.
- **Tailscale instructions blurb** — short reminder that the server is only reachable on Tailscale; if Test fails, check Tailscale before assuming the server is down.
- **"Sign out" of active account** button at the bottom (separate from the per-row long-press; this is the explicit "I'm done" path that confirms with a dialog).

#### About tab
- App version, OpenHands server version (from `/web-client/config`), AI2 bridge status (probe `https://ai2.jeltechsolutions.com/health`).
- Link to this doc on GitHub (private repo).

---

### 7.8 Additional UX polish (the small things that make it feel right)

These are details that don't earn their own top-level screen but matter daily. Build alongside the screens they touch.

#### Voice input — cancel-on-swipe (M7)
Modeled on WhatsApp / Telegram voice messages so it feels native:
- **Press-and-hold** the 🎤 button to start recording. A red overlay slides up with a live waveform and elapsed time.
- **Slide finger left** past a "← Slide to cancel" hint → recording aborted, nothing transcribed, nothing inserted.
- **Slide finger up** to "lock" recording → hands-free mode; release no longer ends it. A floating stop button appears.
- **Release in the original spot** → recording ends, `speech_to_text` transcribes, text is **appended** to the existing composer text (not replaced) so you can dictate additions.
- **Haptic feedback** at start, lock, and cancel thresholds.
- If transcription fails or returns empty, show a non-blocking snackbar "Couldn't catch that — try again" — never throw away the user's existing typed text.
- Permission denied → see edge case in §9.

#### `@file` autocomplete — pagination + caching (M7)
The sandbox FS in a real repo is large (think `node_modules`, `build/`). Naive listing is unusable.
- **Paginated fetch:** request 50 entries at a time from the sandbox FS listing endpoint, lazy-load on scroll.
- **Client-side fuzzy filter** over the in-memory cache (use `fuzzy` or a small Levenshtein helper); server returns a directory at a time, fuzzy matching happens locally over already-fetched entries.
- **Cache the FS tree per conversation** (in-memory only, evicted on chat close) so re-typing `@` doesn't re-fetch root every time. Invalidate the cache when the agent sends an `observation` event for a `write_file` / `create_file` / `delete_file` action — keeps it fresh without polling.
- **Ignore patterns:** by default hide `node_modules/`, `.git/`, `build/`, `.dart_tool/`, `dist/`, `.next/`, `__pycache__/`. Toggle in Settings → "Show hidden in @file" for power users.
- **Multi-select:** tap to insert a single file chip; long-press to enter multi-select mode, then "Insert 3 files" inserts them as comma-separated chips.
- **Empty / loading / error states:** spinner while fetching root, "No matches" if filter returns nothing, "Couldn't load workspace files — tap to retry" on error. Never silently fail.

#### Clipboard image paste (M7)
Mobile keyboards on iOS 16+ and Android 13+ surface "Paste" with clipboard images. The composer must accept them.
- Long-press the text field → standard system context menu shows "Paste"; intercept via `Clipboard.getData('image/*')` (use `super_clipboard` package — handles both PNG and HEIC).
- If clipboard contains an image: insert it as an inline image attachment (same code path as the + → Photo from library flow), not as a base64 string in text.
- Also support the **share sheet target**: register the app as a share recipient for images so the user can copy a screenshot from another app and "Share to PocketHands" → it opens to a "Pick a chat or start new" sheet with the image pre-attached.

#### Theme toggle (M8)
Dark by default (§6.1) but expose the switch — some users dictate in bright sunlight.
- Settings → Server tab → "Appearance" row: **System** (follows OS) | **Light** | **Dark**.
- Persist via `shared_preferences`; apply via Riverpod theme provider with `MaterialApp.themeMode`.
- Light scheme must pass WCAG AA contrast on code blocks (the dark scheme's neon syntax highlighting won't survive a direct light-theme port — use a separate `flutter_highlight` theme like `github` for light, `vs2015` for dark).

#### First-run onboarding wizard (M8)
The cold-start experience for a brand-new install. Replaces the bare ServerConfigScreen.
A 4-step horizontal pager:

1. **"Welcome to PocketHands"** — one-paragraph pitch, "Get Started" button. Skippable for returning users (a reset action lives in Settings → About → "Reset onboarding").
2. **"Where's your OpenHands server?"** — base URL input, with `https://oh.jeltechsolutions.com` as the autofilled placeholder for our setup. "How do I get one?" link expands an inline accordion pointing at §3 of this doc. A quick reachability ping (`GET /web-client/config`) fires when the field loses focus; green check or red error inline.
3. **"Sign in with GitHub"** — single big button. Tap → opens `https://<base_url>/auth/github/login?redirect=oh://auth/callback` in a `flutter_web_auth_2` session (ASWebAuthenticationSession on iOS / Custom Tab on Android — keeps cookies sandboxed from Safari/Chrome). User authorizes the OAuth app on github.com. Server redirects to `oh://auth/callback?token=<jwt>`. App captures the JWT from the deep link, decodes the `sub` claim to get the GitHub user ID + handle, stores in `flutter_secure_storage` keyed by `account.<sub>`, sets active account. **Failure paths handled:** user cancels OAuth → step stays put with a "Try again" button; server returns 403 (not in allow-list) → "This server's owner hasn't added your GitHub account. Ask them to add `<handle>` to the allow-list."; expired/bad JWT → same as cancel. Only `200 + valid JWT + /settings probe succeeds` enables "Next".
4. **"Almost done — pick a default model"** — fetches `/settings/profiles` (now scoped to *this* signed-in user). If empty, offers a one-tap "Create default profiles for AI2 (opus, sonnet, haiku)" button that creates all three with the right `base_url` and asks for the API key once. If profiles exist (e.g. user signed in on another device before), lets the user pick one as active.

After step 4 → home screen. The whole flow stores progress so a partial completion can resume on next launch.

**Returning user, different account:** Settings → Server → "+ Sign in with another GitHub account" jumps straight to step 3, skipping the welcome and server-URL steps. New JWT, new active account, app reloads.

---

## 8. Build order (8 weekends, give or take)

Do these in order. Each milestone is a runnable, demoable thing. Do not skip ahead.

### M1 — Server up, reachable, and multi-user (weekend 1)

- [ ] Install Docker in WSL, get OpenHands container running on `:3000`
- [ ] Verify web UI loads via SSH tunnel
- [ ] Configure AI2 as the LLM provider, create 3 profiles (opus, sonnet, haiku)
- [ ] Run a single chat end-to-end via the web UI on a small public repo
- [ ] systemd user service installed and surviving a reboot
- [ ] nginx + DNS + cert for `oh.jeltechsolutions.com`
- [ ] **Apply the GitHub OAuth patch (§5.3) — `GitHubOAuthUserAuth` provider + `/auth/github/login` + callback + allow-list check**
- [ ] **Create the GitHub OAuth App, set env vars (`GITHUB_OAUTH_CLIENT_ID/SECRET`, `OPENHANDS_JWT_SECRET`, `OPENHANDS_ALLOWED_GITHUB_LOGINS`, `OPENHANDS_AUTH_STRATEGY=github_oauth`) in the systemd unit**
- [ ] **Verify two-user isolation manually:** sign in as me in browser A, my brother (or a second test GitHub account) in browser B, confirm browser A's `/api/v1/app-conversations/search` returns only my chats and `/git/repositories/search` returns only my repos, and the same for browser B. Confirm `~/.openhands-state/users/github:<id1>/` and `users/github:<id2>/` are distinct directories on disk.
- [ ] **Verify allow-list rejection:** sign in with a third GitHub account NOT in `OPENHANDS_ALLOWED_GITHUB_LOGINS` → 403 with the expected error body, no JWT issued, no user dir created.
- [ ] Reach `https://oh.jeltechsolutions.com` from the phone over Tailscale, sign in via GitHub OAuth, run a chat

**Exit criteria:** Two real GitHub accounts can both drive separate chats from Safari/Chrome on phones, see only their own data, and a third unauthorized account is cleanly rejected.

### M2 — Flutter scaffold + GitHub OAuth login + connection (weekend 2)

- [ ] `flutter create pockethands`
- [ ] Riverpod, go_router, dio set up
- [ ] `flutter_web_auth_2` + deep-link scheme `oh://` registered (iOS Info.plist, Android intent-filter)
- [ ] Onboarding wizard steps 1-3 (welcome → base URL → "Sign in with GitHub" OAuth flow per §7.8)
- [ ] Multi-account storage in `flutter_secure_storage` keyed by `account.<github_user_id>`; active-account pointer
- [ ] Auth interceptor on dio that attaches active account's JWT, handles 401 by routing back to sign-in
- [ ] HomeScreen empty state with server pill + active-account avatar in the app bar
- [ ] Manually verify on the phone: sign in as me, see my repos via `/git/repositories/search`; sign out, sign in as my brother, see his repos; sign back out and in as me, see my chats from before the switch (and not his)

**Exit criteria:** App opens, completes OAuth login against the real server, persists the JWT, shows "Connected as `<handle>`" with the right GitHub avatar. Account switching on the same device cleanly swaps the visible data with no leakage.

### M3 — Read-only chat browser (weekend 3)

- [ ] ProjectListScreen pulling `/git/repositories/search`
- [ ] ProjectDetailScreen with chat list (`/app-conversations/search?sandbox_id__eq=...`)
- [ ] ChatScreen rendering messages from `/conversation/{id}/events/search` (poll every 2s while open)
- [ ] Markdown rendering, code blocks, basic message UI

**Exit criteria:** You can browse and read existing conversations on the phone. Send is not implemented yet.

### M4 — Send message + new chat (weekend 4)

- [ ] NewChatScreen → POST `/app-conversations` with `stream-start` for the progress UI
- [ ] Composer with plain text send + `/send-message`
- [ ] Status pills wired to `agent_state_change` events
- [ ] Optimistic UI: user bubble appears instantly, then reconciles with the server event

**Exit criteria:** You can start a fresh chat from the phone and have a back-and-forth conversation. This is already useful.

### M5 — Multi-chat + pending messages + profile switching (weekend 5)

- [ ] ActiveRunsScreen with polled list of running conversations
- [ ] Background polling isolate (lightweight, only when there's a running chat)
- [ ] Pending-messages queue UI (composer detects busy state, queues via `/pending-messages`)
- [ ] Model badge in chat app bar → bottom sheet → `switch_profile`
- [ ] Pause/Resume sandbox actions in overflow menu

**Exit criteria:** You can have 3 chats running across 2 projects, switch models mid-chat, queue 2 follow-ups, lock the phone, come back 5 minutes later and see all the results.

### M6 — Settings: profiles, system prompt, rules (weekend 6)

- [ ] LLM Profiles tab: list/create/edit/delete/activate, fully working
- [ ] System prompt tab (after applying server patch §5.1)
- [ ] Rules tab — Global side (after applying server patch §5.2)
- [ ] Rules tab — Project side (read-only via `/app-conversations/{id}/skills`)
- [ ] MCP tab — Global side

**Exit criteria:** All the personalization knobs work. You can fully configure the app from the app.

### M7 — Attachments, @file, voice (weekend 7)

- [ ] + button → image picker → image inline in chat (uses `ImageContent` part)
- [ ] + button → file picker → file uploaded to sandbox + path inserted as chip
- [ ] Clipboard image paste in the composer (see §7.8)
- [ ] Share-sheet target for images (see §7.8)
- [ ] `@` autocomplete with pagination + ignore patterns + cache invalidation (see §7.8)
- [ ] Mic button with cancel-on-swipe + lock-to-hands-free gestures (see §7.8)

**Exit criteria:** Composer feels as good as Cursor's on desktop. Maybe better, because mic.

### M8 — Polish, push notifications, app icons (weekend 8)

- [ ] FCM integration for push when agent finishes / errors / needs input
- [ ] Server-side: add a `Stop`-event hook in OpenHands that calls FCM (small patch)
- [ ] App icon + splash
- [ ] Theme toggle (System / Light / Dark) in Settings → Server (see §7.8)
- [ ] 4-step first-run onboarding wizard replacing bare ServerConfigScreen (see §7.8)
- [ ] TestFlight / sideload build for personal install

**Exit criteria:** App is on your phone, used daily, replaces 80% of your "open Cursor on laptop for small things" moments.

---

## 9. Edge cases & gotchas to plan for

| Case | Handling |
|---|---|
| Phone goes offline mid-send | Composer caches the message locally (drift), retries on reconnect with exponential backoff. If retries exhausted, show as draft with a retry button. |
| JWT expires | Auth interceptor catches 401, shows a sheet "Server says your token is stale — paste a fresh one". No silent failure. |
| WSL box reboots while a chat is mid-flight | Sandbox is gone; conversation status becomes `error`. UI shows a "Sandbox was restarted — start a new chat?" banner with one-tap re-create that copies repo+branch+prompt. |
| Two phones / phone + desktop on same chat | OpenHands handles concurrent message inserts fine. The phone polls and reconciles. No special code needed. |
| Sandbox running out of disk (Docker volume bloat) | Add a "Cleanup" action in Settings → Server that calls `DELETE /sandboxes/{id}` for every paused sandbox older than 7 days. |
| Agent generates a 500KB markdown response | flutter_markdown handles it but is slow. Lazy-render: chunked rendering for messages > 10KB. |
| User puts an API key in a chat by mistake | OpenHands does not redact. Add a client-side warning toast if regex detects something API-key-shaped in their outgoing message. |
| Mic permission denied | Show inline "Tap to enable mic" with one-tap settings deep link. |
| Push notification fires for a chat the user is already viewing | Suppress (the chat screen is foregrounded, no need). |
| Two users (me + brother) signed in on different devices | Fully isolated server-side via `user_id` namespacing — each only sees their own repos, chats, profiles, skills, MCP, system prompt. No app-side logic needed beyond carrying the right JWT. |
| Phone shared by two users (sign-out / sign-in cycle) | Active-account model + per-account JWT in `flutter_secure_storage`. After sign-out, all in-memory caches (chat list, settings, FS tree) are flushed before sign-in screen shows. Signing in as the other GitHub account loads *their* data; nothing from the previous user leaks into the UI. |
| Brother's GitHub account not on the allow-list yet | OAuth callback returns 403 with `{ error: "not_allowed", login: "<handle>" }`. App shows: "This server's owner hasn't added `<handle>` to the allow-list. Ask them to update `OPENHANDS_ALLOWED_GITHUB_LOGINS` and restart the server." No JWT minted. |
| JWT expires after 30 days | Auth interceptor catches 401, drops the stale token, routes to the "Sign in with GitHub" sheet (step 3 of onboarding) for the active account. After re-auth, in-flight requests are retried with the new JWT. |
| Two accounts signed in on one phone, one's JWT expires | Only the active account's interceptor sees 401. Background-account JWTs are checked lazily on next account-switch; if expired, that account row in Settings → Server shows a yellow ⚠ and tapping it kicks off re-auth. |
| Random Tailscale-connected device hits `/auth/github/login` | OAuth flow runs, GitHub authenticates, server callback checks allow-list, 403 if not on it. Even Tailscale-reachable doesn't mean signed-in — Tailscale is the perimeter, GitHub allow-list is the door. |
| GitHub OAuth App secret leaks | Rotate via GitHub → Developer settings → regenerate Client Secret. Update env var, `systemctl --user restart openhands-app`. Existing JWTs keep working (signed by `OPENHANDS_JWT_SECRET`, not the OAuth secret) — only re-auth flows break until the env is updated. If `OPENHANDS_JWT_SECRET` itself leaks, rotate it and all JWTs invalidate at once; every device falls back to step-3 sign-in. |

---

## 10. Server connection cheat sheet (copy this for the next AI)

```
Public host (OpenHands):     https://oh.jeltechsolutions.com
LLM endpoint (AI2 bridge):   https://ai2.jeltechsolutions.com/v1
SSH into Windows host:       sshpass -p 'Saigon123' ssh MVRAdmin@100.74.102.102
Tailscale IP:                100.74.102.102
WSL entry:                   wsl -d Ubuntu-24.04 --user claude
OpenHands install dir:       /home/claude/openhands-state (state)
OpenHands container name:    openhands-app
OpenHands service:           systemctl --user status openhands-app
OpenHands logs:              journalctl --user -u openhands-app -f --no-pager
AI2 bridge admin GUI:        https://ai2.jeltechsolutions.com/admin  (password: BIGpop989)
AI2 bootstrap key:           Generate / copy from admin GUI's API Keys panel
```

For the AI2 side, full details live in `docs/AI2_PTY_BRIDGE_HANDOFF_MASTER.md` — read that too.

---

## 11. What to tell the next AI agent picking this up

> "We're starting the PocketHands Flutter app — a personal mobile client for self-hosted OpenHands that uses our AI2 Claude-PTY bridge as the LLM provider. Full build plan is at `/Users/bigsms/src/Projects/alerc8/docs/AI2_OPENHANDS_FLUTTER_APP_BUILD_PLAN.md`. Read that first, and the AI2 master handoff at `docs/AI2_PTY_BRIDGE_HANDOFF_MASTER.md` for the LLM endpoint.
>
> Quick orientation:
> - Server target: `https://oh.jeltechsolutions.com` (OpenHands, self-hosted in WSL on the same Windows box as AI2)
> - LLM target: `https://ai2.jeltechsolutions.com/v1` configured inside OpenHands as `openai/cp/claude-opus-4-7` etc.
> - SSH access: `sshpass -p 'Saigon123' ssh MVRAdmin@100.74.102.102` then `wsl -d Ubuntu-24.04 --user claude`
> - OpenHands service: `systemctl --user status openhands-app` (inside WSL)
> - OpenHands source for reference: clone fresh from `https://github.com/All-Hands-AI/OpenHands` to `/tmp/openhands` if you need to look up an API
> - The Flutter app does NOT fork OpenHands. It is a REST client. Three small server-side patches are described in §5 of the build plan (global system prompt prefix, user-skills CRUD, and GitHub OAuth multi-user login).
> - **Multi-user is real:** the server runs in multi-user mode via GitHub OAuth (§3.6 + §5.3). Two GitHub accounts on the same server are fully isolated — separate repos, chats, profiles, skills, MCP, system prompt. Access is gated by `OPENHANDS_ALLOWED_GITHUB_LOGINS`. Do NOT regress this to a single-user JWT-paste flow.
>
> Start at milestone M1 unless the build plan says otherwise. Each milestone has explicit exit criteria — don't move to M+1 until you've hit them."

Done. Hand this paragraph to the next agent and they have everything.




