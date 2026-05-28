# Joseph smoke runbook — Login With Either (GitHub OR GitLab, identity aliasing)

> **Status: [DEFERRED — Joseph runs E2E].** Ralph cannot perform this step
> unattended: it needs two real OAuth sign-ins (one GitHub, one GitLab), a live
> PocketHands/OpenHands server, real JWTs captured from the `oh://auth/callback`
> redirect, and a real link → merge → unlink sequence against on-disk user state.
> Per Joseph's standing E2E policy (`.ralph/guardrails.md` SEED rule; PRD §5.4,
> §7 last bullet) Ralph's deliverable is THIS runbook + the shipped server/Flutter
> code; the live run is Joseph's job. Ralph does NOT execute any step below.
>
> Satisfies tracker box **T-LE-P4** and PRD acceptance criterion **AC-S1**
> ("curl `whoami` returns the correct linked_providers list against a freshly
> seeded user state — Joseph runs this manually").

- **Date written:** 2026-05-28
- **PRD:** `.ralph/prd.md` — *PocketHands: Login With Either (GitHub OR GitLab, with Identity Aliasing)* — §0 (scenarios A–F), §1.2 (API contract), §3 (AC-S1)
- **Author:** Ralph (iter-043) — server code shipped Phase 0–5, Flutter Phase 6
- **Runs on:** one device/emulator with the built PocketHands app + Joseph's
  Mac/WSL host where the PocketHands/OpenHands server runs
- **Recon companion:** `docs/test-reports/2026-05-28-login-with-either-recon.md`

---

## 0. What this proves

A single human with BOTH a GitHub and a GitLab account can:

1. **Sign in with either provider** and land in the SAME PocketHands account
   (same canonical `sub`, same on-disk `~/.openhands/users/<canonical>/`, same
   chats/sandbox/MCPs) once the two are linked — the user-facing promise (PRD §0).
2. **Link the second provider** from Settings → Linked Providers, writing one
   alias row `auth_provider:<id> → canonical`.
3. **Recover from the orphan-account case** (already signed up separately with
   both providers in the past) via the explicit merge dialog — NOT a silent merge.
4. **Unlink the secondary** provider without orphaning the account, while the
   server REFUSES to unlink the primary-only provider (400).

The hermetic slices already pass in tests Ralph runs (do NOT re-run here — these
are the green baseline this manual run upgrades to real OAuth):

- Sign-in alias resolution: `tests/auth_aliases/test_gitlab_login_aliased.py`,
  `test_github_callback_with_alias.py`, `test_login_dangling_alias.py`,
  `test_login_corrupted_aliases.py`.
- Link conflict + happy path: `test_link_conflict_detection.py`,
  `test_link_no_conflict.py`.
- Merge: `test_merge_abandon.py`, `test_merge_migrate.py`,
  `test_merge_orphan_recently_active.py`.
- Delete symmetry: `test_delete_github_primary_only_refuses.py`,
  `test_delete_github_secondary_succeeds.py`.
- whoami: `test_whoami.py`. **Isolation gate:** `test_isolation_aliases.py` (AC-11).

This runbook is the **real-OAuth, real-server** upgrade those tests cannot do.

---

## 1. Prerequisites (Joseph provides — Ralph cannot)

| Need | Why Ralph can't | How Joseph gets it |
|------|-----------------|--------------------|
| A built PocketHands app on one device/emulator | Ralph never installs on emulator / drives ADB (standing E2E policy) | `flutter build apk --debug` then install |
| **One GitHub account + one GitLab account** (same human, different orgs OK) | Real OAuth sign-ins; second account Ralph cannot synthesize | Two logins Joseph controls |
| A live PocketHands/OpenHands server reachable by the app, with **BOTH** providers configured | No server in the loop sandbox | The deployed instance, e.g. `https://oh.jeltechsolutions.com` |
| Server env: `POCKETHANDS_GITHUB_*` AND `POCKETHANDS_GITLAB_*` OAuth client id/secret set, `OPENHANDS_AUTH_STRATEGY=github_oauth`, `OPENHANDS_JWT_SECRET` set | Secrets live outside Ralph's reach | Already in the deploy env (see `pockethands/docs/DEPLOY_RUNBOOK.md`) |
| Host shell access to `~/.openhands/` (or `$OPENHANDS_USERS_DIR`) | Ralph never SSH/host-diagnostics on WSL (AGENTS.md rule 1) | Joseph's terminal on the server host |
| `jq` + `curl` on the host | — | `apt install jq curl` |

Set these once in the host shell for the curl steps below:

```bash
export OH="https://oh.jeltechsolutions.com"     # your PocketHands server base URL
export USERS_DIR="${OPENHANDS_USERS_DIR:-$HOME/.openhands/users}"
```

### Capturing a JWT (needed for every curl step)

The app receives its JWT via the `oh://auth/callback?token=<JWT>` deep link after
OAuth. To get a bearer token for curl, do ONE of:

- **From the app (easiest):** sign in, then in the running app's logs / a debug
  build's token inspector copy the `Authorization: Bearer …` value it sends.
- **From a browser:** open `"$OH/auth/github/login?redirect=oh://auth/callback"`
  (or `…/auth/gitlab/login?…`), complete OAuth; the browser fails to open the
  `oh://` scheme but the address bar shows `oh://auth/callback?token=<JWT>` —
  copy everything after `token=`.

Then: `export JWT_GH="<github-session-jwt>"` / `export JWT_GL="<gitlab-session-jwt>"`.

> A JWT is a credential. Use throwaway test accounts; do not paste a production
> token into shared logs. Tokens expire after 30 days (PRD §0 Scenario F).

---

## 2. The walkthrough

Run the steps **in order** — later steps depend on alias rows written earlier.

### Step 1 — Brand-new sign-in with GitHub establishes the canonical (Scenario A.1–2)

On the device: Welcome screen shows **both** "Sign in with GitHub" and "Sign in
with GitLab" buttons (AC-F1; only shown for providers the server reports
configured via `/api/v1/web-client/config`).

- [ ] Tap **Sign in with GitHub** → OAuth → app lands signed in.
- [ ] Capture `JWT_GH`. Confirm the canonical identity:

```bash
curl -sS -H "Authorization: Bearer $JWT_GH" "$OH/api/v1/auth/whoami" | jq .
# Expect:
# {
#   "canonical_user_id": "github:<YOUR_GH_ID>",
#   "primary_provider":  "github",
#   "auth_provider":     "github",          # signed in directly as canonical
#   "auth_provider_id":  "github:<YOUR_GH_ID>",
#   "login":             "<your-github-handle>",
#   "linked_providers":  [ { "kind": "github", ... } ]   # gitlab not linked yet
# }
```

- [ ] Host check — the canonical folder exists:

```bash
ls -d "$USERS_DIR"/github:* 2>/dev/null    # expect github:<YOUR_GH_ID>/
ls "$USERS_DIR"/identity_aliases.json 2>/dev/null \
  || echo "no alias file yet — fine, table is empty until first link"
```

### Step 2 — Link the GitLab account (Scenario A.3 — writes ONE alias row)

In the app: **Settings → Linked Providers → "Link GitLab account"** → OAuth with
the GitLab account.

- [ ] No-conflict path (the GitLab id has never signed up separately): the link
      succeeds, the screen now shows GitLab as **Linked**.
- [ ] Confirm the alias row was written `gitlab:<GL_ID> → github:<GH_ID>`:

```bash
jq '.aliases' "$USERS_DIR/identity_aliases.json"
# Expect a single key:
# { "gitlab:<GL_ID>": { "canonical": "github:<GH_ID>", "linked_at": "...", "linked_via_jwt_iat": ... } }
```

- [ ] whoami now lists both providers:

```bash
curl -sS -H "Authorization: Bearer $JWT_GH" "$OH/api/v1/auth/whoami" \
  | jq '.linked_providers | map(.kind)'      # expect ["github","gitlab"] (order may vary)

curl -sS -H "Authorization: Bearer $JWT_GH" "$OH/api/v1/auth/linked-providers" \
  | jq '.providers | map({kind, provider_id})'
# Each row carries provider_id (e.g. "github:<GH_ID>" / "gitlab:<GL_ID>") so the
# app can compare against the JWT sub to mark the primary (PRD §1.2 / AC-F4).
```

### Step 3 — Sign in with the OTHER provider → land in the SAME account (Scenario A.4–5)

This is THE promise. Sign out (or uninstall/reinstall), then on the Welcome
screen tap **Sign in with GitLab** → OAuth with the SAME GitLab account.

- [ ] Capture the new session token `JWT_GL`. It resolves to the canonical:

```bash
curl -sS -H "Authorization: Bearer $JWT_GL" "$OH/api/v1/auth/whoami" | jq .
# Expect — sub is the ORIGINAL canonical, NOT gitlab:<GL_ID>:
# {
#   "canonical_user_id": "github:<GH_ID>",     # <-- canonical preserved
#   "primary_provider":  "github",
#   "auth_provider":     "gitlab",             # informational: signed in via GitLab
#   "auth_provider_id":  "gitlab:<GL_ID>",
#   ...
# }
```

- [ ] **The app shows the SAME data** (same chats, same sandbox, same MCPs) as in
      Step 1 — because every path keys on the canonical `sub`, never on
      `auth_provider` (PRD §1.1, AC-11). The account-info line reads
      *"Signed in via GitLab as <gitlab-handle>"* (AC-F6) derived from whoami's
      `auth_provider`, NOT the JWT sub.
- [ ] Host check — signing in via GitLab did **NOT** create a stray
      `gitlab:<GL_ID>/` account dir (alias resolution short-circuits it):

```bash
test -d "$USERS_DIR/gitlab:<GL_ID>" \
  && echo "FAIL: stray gitlab account dir was created" \
  || echo "OK: no stray gitlab dir — alias resolved to canonical"
```

### Step 4 — Orphan-conflict + merge (Scenario C)

This requires a GitLab account that ALREADY has its own PocketHands account with
data (an "orphan"). To set up: with a **second, different** GitLab account, sign
in fresh (creates `gitlab:<ORPHAN_ID>/`), start one chat so it has data, sign out.
Then sign back in as your GitHub canonical and try to **Link** that orphan GitLab.

- [ ] The link callback detects the orphan and the app shows the **merge dialog**
      (AC-F5) with three buttons. Server returned `?link=conflict&conflict_id=…`
      and wrote `pending_merges.json` under the canonical dir:

```bash
jq . "$USERS_DIR/github:<GH_ID>/pending_merges.json"   # expect the orphan entry
```

- [ ] Resolve via the merge endpoint (the dialog calls this; you can also curl it).
      Try **abandon_orphan** first:

```bash
curl -sS -X POST -H "Authorization: Bearer $JWT_GH" \
  -H 'Content-Type: application/json' \
  -d '{"orphan_provider_id":"gitlab:<ORPHAN_ID>","strategy":"abandon_orphan"}' \
  "$OH/api/v1/auth/linked-providers/merge" | jq .
# Expect 200:
# { "canonical_user_id": "github:<GH_ID>",
#   "orphan_archived_to": "gitlab:<ORPHAN_ID>.orphan-<ts>" }
```

- [ ] Host check — orphan dir preserved (renamed, NEVER deleted — §4.2), alias row
      written, pending cleared:

```bash
ls -d "$USERS_DIR"/gitlab:<ORPHAN_ID>.orphan-* 2>/dev/null   # expect the archive
jq '.aliases["gitlab:<ORPHAN_ID>"].canonical' "$USERS_DIR/identity_aliases.json"
# → "github:<GH_ID>"
test -f "$USERS_DIR/github:<GH_ID>/pending_merges.json" \
  && jq 'has("gitlab:<ORPHAN_ID>")' "$USERS_DIR/github:<GH_ID>/pending_merges.json" \
  || echo "pending cleared"
```

- [ ] (Optional) To exercise **migrate_into_current** instead, repeat the orphan
      setup with a fresh orphan id and pass `"strategy":"migrate_into_current"`.
      Expect chats copied into the canonical's `chats/` (collisions suffixed
      `.from-merged-orphan`), the orphan archived to `…merged-<ts>/`, and one line
      appended to `~/.openhands/merge_audit.jsonl` (§4.3):

```bash
tail -n1 "$HOME/.openhands/merge_audit.jsonl" | jq .   # canonical/orphan/strategy/chats_migrated
```

- [ ] **Guard check (do NOT skip):** an attempt to merge an orphan that signed in
      within the last 5 minutes returns **409 `orphan_recently_active`** (§1.3).
      If you just created the orphan, wait 5 min before merging or expect this 409
      first — that is correct behaviour, not a bug.

### Step 5 — Unlink the secondary, and confirm the primary is protected (Scenarios D, E)

- [ ] Unlink the SECONDARY provider (GitLab, since GitHub is primary here):

```bash
curl -sS -o /dev/null -w '%{http_code}\n' -X DELETE \
  -H "Authorization: Bearer $JWT_GH" \
  "$OH/api/v1/auth/linked-providers/gitlab"      # expect 204
```

- [ ] Confirm the alias row is gone but the account still works:

```bash
jq '.aliases | has("gitlab:<GL_ID>")' "$USERS_DIR/identity_aliases.json"   # → false
curl -sS -H "Authorization: Bearer $JWT_GH" "$OH/api/v1/auth/whoami" \
  | jq '.linked_providers | map(.kind)'           # gitlab dropped; github remains
```

- [ ] **Primary protection (Scenario E / AC-9):** with only GitHub linked,
      attempting to unlink GitHub must be REFUSED:

```bash
curl -sS -X DELETE -H "Authorization: Bearer $JWT_GH" \
  "$OH/api/v1/auth/linked-providers/github" | jq .
# Expect 400:
# { "reason": "cannot_unlink_primary_provider",
#   "hint": "Sign in with your other linked provider first, then unlink GitHub from there." }
```

  In the app the GitHub row's Unlink button is **disabled with a tooltip** in this
  state (AC-F4). After re-linking GitLab, unlinking GitHub from a GitLab session
  IS allowed (the account is not left orphaned) — optional to re-verify.

---

## 3. Pass criteria

✅ **PASS** if all hold:

1. Welcome shows both provider buttons when both are configured (AC-F1).
2. Step 1 whoami returns `auth_provider == "github"`, canonical `github:<GH_ID>`.
3. Step 2 writes exactly ONE alias row `gitlab:<GL_ID> → github:<GH_ID>`; whoami
   lists both providers; each linked-providers row carries `provider_id`.
4. Step 3 — signing in via GitLab resolves to the SAME canonical `github:<GH_ID>`
   (`auth_provider == "gitlab"`), shows the same data, and creates NO stray
   `gitlab:<GL_ID>/` dir.
5. Step 4 — orphan link triggers the merge dialog (no silent merge); merge
   archives (never deletes) the orphan dir, writes the alias row, clears pending;
   `orphan_recently_active` 409 fires inside the 5-minute window.
6. Step 5 — secondary unlink → 204 + alias row removed; primary-only unlink → 400
   `cannot_unlink_primary_provider`.

❌ **FAIL / triage:**

- Step 3 whoami returns `canonical_user_id: "gitlab:<GL_ID>"` (not the GitHub
  canonical) → alias lookup not wired into the GitLab login callback; check
  `gitlab_oauth.py` `gitlab_login_callback` → `identity_aliases.resolve_canonical`.
- A stray `gitlab:<GL_ID>/` dir appears in Step 3 → callback created a new account
  instead of resolving the alias. **Isolation-adjacent — stop and file an issue.**
- Orphan link merges silently with no dialog, or the orphan dir is DELETED rather
  than renamed `.orphan-<ts>/`/`.merged-<ts>/` → merge safety regression (§4.2).
- Primary-only `DELETE /github` returns 204 → the account can be orphaned;
  AC-9/§1.3 guard regressed. **Stop and file a security issue — do NOT ship.**
- Any `whoami`/`linked-providers`/`merge` call returns 401 for a valid GitLab
  session JWT → the `get_instance` sub-validation still rejects non-`github:`
  subs (recon landmine). Re-check the canonical-set widening.
- Alias file unreadable → expect **503 `identity_table_unavailable`** on sign-in,
  NOT a silent fallthrough to canonical=auth-provider (§1.3). A 200 here is a
  P0 isolation bug.

---

## 4. Cleanup

```bash
# In-app: unlink any test providers; archive/delete test chats.
# Host (optional) — remove throwaway test users' state + archives:
#   rm -rf "$USERS_DIR"/github:<GH_ID> "$USERS_DIR"/gitlab:<GL_ID> \
#          "$USERS_DIR"/gitlab:<ORPHAN_ID>.orphan-* "$USERS_DIR"/gitlab:<ORPHAN_ID>.merged-*
#   # The alias file keeps timestamped backups: identity_aliases.json.bak.<ts> (last 10).
# Revoke the throwaway OAuth grants at github.com / gitlab.com.
```

---

## 5. Sign-off

| Check | Result |
|-------|--------|
| Both provider buttons on Welcome (AC-F1) | ☐ yes ☐ no |
| Step 1 whoami canonical = `github:<id>`, `auth_provider=github` | ☐ yes ☐ no |
| Step 2 one alias row written; both providers listed | ☐ yes ☐ no |
| Step 3 GitLab sign-in → SAME canonical, no stray dir | ☐ yes ☐ no |
| Step 3 account shows same data ("Signed in via GitLab") | ☐ yes ☐ no |
| Step 4 merge dialog shown (no silent merge) | ☐ yes ☐ no |
| Step 4 orphan archived (not deleted) + alias + pending cleared | ☐ yes ☐ no |
| Step 4 `orphan_recently_active` 409 inside 5-min window | ☐ yes ☐ no |
| Step 5 secondary unlink 204 + row removed | ☐ yes ☐ no |
| Step 5 primary-only unlink refused 400 | ☐ yes ☐ no |

| Field | Value |
|-------|-------|
| Run by | Joseph |
| Date run | _____________ |
| Server URL | _____________ |
| GitHub `github:<id>` | _____________ |
| GitLab `gitlab:<id>` | _____________ |
| Orphan `gitlab:<id>` | _____________ |
| Result | ☐ PASS ☐ FAIL (notes: __________) |

When Joseph completes this and it PASSes, AC-S1 and the PRD §0 user-facing promise
are satisfied by the real run; this doc is the record.
