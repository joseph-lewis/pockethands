# MCP Privacy + Isolation + Marionette — Joseph's Manual E2E Script

**PRD:** MCP_PRIVACY_AND_ISOLATION · **Date:** 2026-05-27 · **Author:** Ralph loop
**Audience:** Joseph. This is the STOP-gate deliverable (T-MP-47): everything the
Ralph loop deferred because it needs a running server, real Docker, an emulator,
a second real user account, or the OpenHands Python venv. Run these AFTER the
overlay is deployed.

**Read first:** `2026-05-27-mcp-privacy-smoke.md` (what Ralph verified in-loop and
why each row below is DEFERRED). The two curl appendices are reproduced/linked
here so this doc is self-contained:
`2026-05-27-mcp-privacy-submit-new-curl.md` (T-MP-45) and the smoke doc's
Appendix A (T-MP-44). Marionette deploy steps live in
`docs/MARIONETTE_DEPLOY_RUNBOOK.md` — this doc only references them, not duplicates.

> **Convention:** `$BASE` = deployed OpenHands server base URL; `$ADMIN_JWT` = a
> JWT whose `user_safe_id` ∈ `OH_ADMIN_USER_SAFE_IDS` (default `joseph-lewis`);
> `$USER_JWT` / `$USER_JWT_B` = two *different* non-admin authenticated identities
> (the cross-user isolation checks need a genuine second account — Ralph cannot
> synthesize one, which is why these are yours).

---

## 0. Prereqs / deploy (one-time per E2E run)

- [ ] Rebuild + scp the overlay image (`.pockethands-patches/v0/...`) per AGENTS.md
      rule 1; restart `openhands-app`. (Ralph committed the overlay; the rebuild +
      redeploy is yours — PRD §12 "Can I rebuild + scp the docker image?" → No, deploy is Joseph's.)
- [ ] Confirm the kill-switch default: `OH_PER_USER_RECONCILER_ENABLED` is **unset/`0`**
      in prod (`app.py:162` gate). The per-user reconciler must be DARK until you
      explicitly flip it (Definition-of-Done item 8).
- [ ] In the OpenHands server venv: `pytest tests/mcp_catalog/` and
      `pytest .pockethands-patches/v0/tests/mcp_catalog/ .pockethands-patches/v0/tests/mcp_community/`
      → all green. (AC-Q2. Ralph authored these but cannot run them — `pytest` +
      `pydantic`/`openhands` are not installed on the Mac.)
- [ ] `cd pockethands && flutter test` → all green; `flutter analyze` → zero NEW
      warnings on touched files. (AC-Q3 / AC-Q1.)

---

## 1. Phase 1 — Catalog UI privacy (live curl + visual)

Verifies AC-CAT-1/3/4 against a real server (in-loop only the stripping *logic*
was code-verified; see smoke doc Appendix A for the full contract).

- [ ] **Two-token curl** (full commands in smoke doc Appendix A). Quick form:
  ```bash
  curl -s -H "Authorization: Bearer $USER_JWT"  "$BASE/api/v1/admin/mcp-catalog" > /tmp/cat-nonadmin.json
  curl -s -H "Authorization: Bearer $ADMIN_JWT" "$BASE/api/v1/admin/mcp-catalog" > /tmp/cat-admin.json
  # non-admin leaks no admin field + status_label is curated:
  jq -e 'all(.[]; (keys - ["name","description","disabled","status_label"]) == []
          and (.status_label | IN("active","inactive","restarting","disabled")))' /tmp/cat-nonadmin.json
  # admin keeps raw fields AND adds status_label:
  jq -e 'all(.[]; has("status_label") and (has("port") or has("image") or has("status")))' /tmp/cat-admin.json
  curl -s -o /dev/null -w '%{http_code}\n' "$BASE/api/v1/admin/mcp-catalog"   # expect 401
  ```
- [ ] **Visual (installed APK / emulator):** open the MCP Catalog screen as a
      non-admin user. Each row shows ONLY name + one-line description + an
      `Active/Inactive/Restarting/Disabled` chip. Confirm NO port number, NO image
      hash, NO raw `Up 4 hours (healthy)` docker string, NO last-health line, and
      NO "MVR / Hub2One" text anywhere.

---

## 2. Phase 2 — Submit New MCP form (live curl + UI flow)

Verifies AC-SUB-1..5 end-to-end. Full curl reproduction (POST→201→GET, valid
payload, 401/403 expectations) is in `2026-05-27-mcp-privacy-submit-new-curl.md` —
run that script first, then the UI flow:

- [ ] **Live curl:** follow `2026-05-27-mcp-privacy-submit-new-curl.md` steps 1–4
      (POST a valid submission → 201; GET list finds the new id; GET detail echoes
      `yaml_body`; no-auth → 401). If POST → 403, set `OH_MCP_COMMUNITY_SUBMITTERS`
      (closed-beta gate working as designed).
- [ ] **UI flow (installed APK):** Settings → MCP Community → **My Submissions** →
      tap the **"+ Request a new MCP"** FAB → fill the form (name `my-cool-mcp`,
      desc ≥20 chars, image `ghcr.io/...:tag`, port 4500, category C). Confirm the
      live YAML preview updates as you type.
- [ ] Submit invalid input first (empty name, port 80, port 99999) → inline errors
      block submit; Submit button is disabled while invalid/in-flight.
- [ ] Submit valid → 201 → form clears + SnackBar "Submission received — review
      pending"; tap its **View** action → lands on My Submissions with the new row.
- [ ] Re-submit the SAME name → 409 surfaces as an inline error on the name field
      ("already exists"), not a crash.

---

## 3. Phase 3 — Marionette deploy (Windows host + WSL)

The runbook is the source of truth — execute `docs/MARIONETTE_DEPLOY_RUNBOOK.md`
sections 2–6 in order. Checklist mirror:

- [ ] Windows host prereqs installed (Android SDK platform-tools, system image
      `android-34;google_apis_playstore;x86_64`, AVD Manager).
- [ ] Build the AVD template `AVD_TEMPLATE_Pixel6API34` once (runbook §3). If the
      runbook left a `<TODO confirm exact cmd>` placeholder, fill in the real
      `avdmanager create avd` invocation and resolve the matching FOLLOW-UP.
- [ ] Install `windows_bridge/main.py` as a Windows service (NSSM); generate
      `WINDOWS_BRIDGE_TOKEN` (`openssl rand -hex 32`); set `WINDOWS_BRIDGE_PORT=6100`.
- [ ] WSL: add `WINDOWS_BRIDGE_URL=http://100.74.102.102:6100` + `WINDOWS_BRIDGE_TOKEN=<same>`
      to `~/openhands-app.env`; restart `openhands-app`.
- [ ] Bridge smoke: `curl -H "Authorization: Bearer $WINDOWS_BRIDGE_TOKEN" http://100.74.102.102:6100/health` → 200,
      then `docker exec openhands-app curl ... oh-mcp-marionette:6100/health` → 200 (AC-MAR-1).
- [ ] Optional: `docker build pockethands/mcp-catalog/builds/marionette/` on WSL;
      if it fails, file a FOLLOW-UP (do NOT troubleshoot here — T-MP-22 policy).

---

## 4. Phase 4 — Per-user reconciler real-Docker E2E (AC-PU-4 real variant)

In-loop Ralph ran the synthetic 2-user tick against a `DockerRunner` stub only
(`test_background_reconciler_two_users.py`). The REAL-docker variant is yours.
**This is the load-bearing E2E** — it's the only check that exercises live
container/volume provisioning.

- [ ] Flip `OH_PER_USER_RECONCILER_ENABLED=1` and restart `openhands-app`. Tail the
      logs and confirm a tick fires every ~60s with no top-level exception.
- [ ] As **user A** (`$USER_JWT`): opt into MemPalace + Sentinel. As **user B**
      (`$USER_JWT_B`): opt into Obsidian + Playwright. Wait one tick.
- [ ] On WSL: `docker ps` shows `oh-mcp-mempalace-<A>`, `oh-mcp-sentinel-<A>`,
      `oh-mcp-obsidian-<B>`, `oh-mcp-playwright-<B>` (substitute each user's
      `user_safe_id`). Each per-user named volume exists
      (`docker volume ls | grep oh-mcp-`).
- [ ] **Idempotency (AC-PU-5):** with no opt-in changes, the next 2–3 ticks create
      NO new containers/volumes (logs show "no actions").
- [ ] **Cross-user isolation (AC-PU-4c):** confirm no cross-talk — A's MemPalace
      graph / Sentinel projects are NOT visible to B and vice-versa (each is its own
      container + volume + SQLite DB by construction).
- [ ] **Opt-OUT (AC-PU-6):** user B un-opts Obsidian → tick → `oh-mcp-obsidian-<B>`
      is removed and the vault dir is archived (`archive_then_delete`). User B
      un-opts Playwright → tick → container removed (`hard_delete_immediate`, no
      archive). Repeat-spot-check the other MCPs' cleanup strategies.
- [ ] **Marionette opt-in (needs Phase 3 deployed):** a user opts into Marionette →
      tick → `HttpWindowsBridgeCaller` clones the AVD via the Windows bridge and the
      emulator starts. Opt-out → AVD deleted.
- [ ] **Admin status endpoint:** `curl -H "Authorization: Bearer $ADMIN_JWT" "$BASE/api/v1/admin/reconciler/status"`
      returns the last ≤10 tick reports (T-MP-38 ring buffer). Confirm metrics
      (`per_user_resources_provisioned_total`, `reconciler_tick_errors_total`,
      `reconciler_tick_duration_seconds`) are emitted (T-MP-39).
- [ ] When done validating, decide whether to leave `OH_PER_USER_RECONCILER_ENABLED=1`
      (go-live) or flip back to `0` (stay dark). Default ships dark.

---

## 5. Optional one-time data migration (PRD §12)

Not required. If you want your existing MemPalace knowledge graph inside your
per-user palace, copy once (server idle):

```bash
# Joseph only, manual, optional. <joseph_safe_id> = your user_safe_id.
docker cp /old/shared/chroma.sqlite3 \
  $(docker volume inspect oh-mcp-mempalace-<joseph_safe_id>-data -f '{{.Mountpoint}}')/chroma.sqlite3
```

---

## 6. Sign-off

- [ ] All boxes above ticked (or consciously skipped with a note).
- [ ] Update `docs/follow_ups.md` with anything new this E2E surfaced.
- [ ] Update `.ralph/state.json` → `status: completed` and record the final commit
      `[POCKETHANDS_MCP_PRIVACY_AND_ISOLATION] done` per Definition-of-Done item 11.

**Bottom line:** Ralph verified all catalog-privacy / YAML-isolation / Submit-New /
Marionette-catalog-row / reconciler *logic* via authored unit/widget/integration
tests and the one directly-runnable git-grep check. This script covers the
runtime-only remainder: a live server, real Docker, a real emulator, and a genuine
second user account — the things Ralph structurally cannot do from the loop.
