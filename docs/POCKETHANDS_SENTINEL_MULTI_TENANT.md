# POCKETHANDS_SENTINEL_MULTI_TENANT

> Make Sentinel safe for commercial multi-user deployment by giving every
> PocketHands user their own provider/model/key inside the same Sentinel
> install — without breaking the Mac-side single-tenant install used by
> the operator (Joseph) and other power users today.
>
> Strategy A from the recon: each PocketHands user maps to one Sentinel
> user; PocketHands' server pushes the user's chosen `LlmProfile` into
> Sentinel via `POST /v1/me/providers`; Sentinel's existing
> `pickProviderAndModel(projectId, deps)` grows a tier-0 "user profile"
> lookup before the existing project/global tiers. UI surface in
> PocketHands is a single tile — **"Default Sentinel Review Model"** —
> on the LLM Profiles screen, mirroring the **"Default Ralph Wiggums
> Loop Model"** tile from
> `POCKETHANDS_RALPH_MULTI_MODEL_RUNNER.md`.

---

## 0. TL;DR

- **Today**: Sentinel is single-tenant. One operator. One
  `SENTINEL_API_TOKEN` bearer (`/Users/bigsms/src/Personal/Sentinal/.env`
  line 24). One global `SENTINEL_SECRET_KEY` AES-256-GCM vault.
  Providers, models, projects, runs — all stored in one shared SQLite
  at `./data/sentinel.db` with **zero user/tenant scoping in the schema**
  (verified: `rg -i 'user_id|tenant|owner' apps/core/src/db/schema.ts`
  returns zero matches).
- **Problem**: When PocketHands commercialises, every public user that
  calls `sentinel_review(...)` from their per-user OpenHands sandbox
  will execute against the operator's personal OpenAI key. That is
  both a cost-shifting bug and a security boundary violation.
- **Fix**: A new opt-in `SENTINEL_MULTI_TENANT_MODE=1` env flag flips
  Sentinel from "single global bearer + global provider pool" into
  "JWT auth + per-user provider rows + per-user model picker". The
  flag is OFF by default — Mac install unchanged; WSL/Docker install
  for PocketHands turns it on.
- **PocketHands side**: One new settings field —
  `default_sentinel_review_profile` — surfaced as a settings tile
  named exactly **"Default Sentinel Review Model"**. When the user
  picks a profile, PocketHands' server calls Sentinel's new
  `POST /v1/me/providers` to upsert that user's provider row. Then
  every subsequent `sentinel_*` MCP call from the user's sandbox
  carries the user's JWT, and Sentinel picks the user's model
  automatically.
- **Architectural surface**: Recon nailed this at ~1 dev-week of
  mechanical work — Sentinel's `production-engine-factory.ts:202-267`
  picker already keys on `projectId`, growing to
  `({projectId, userId}, deps)` is additive. The hard parts are the
  schema migration and the tenant-scoped repos, not the model logic.
- **Out of scope**: Per-user envelope encryption (workspace-wide DEK
  is fine for v1). Native Anthropic / Google providers (everything
  stays OpenAI-compatible — Anthropic via OpenRouter, Google via
  OpenRouter or LiteLLM, Ollama native). Replacing Sentinel
  altogether.

---

## 1. Why we're doing this

### 1.1 User pain (verbatim ask, 2026-05-27)

> "Question regarding Sentinel. […] For our docker / wsl server do we
> have the ability for users to add their own GPT / other AI model as
> the sentinel? Or is sentinel hardcoded with my personal GPT account?
> I think we need sentinel to be editable so people can sign in / use a
> different model for their sentinel so when I commercialise this app,
> the public users aren't using my personal GPT account with sentinel.
> […] Ideally in the pockethands app they just assign one of their own
> existing AI models they can assign to sentinel? Just like how they
> assign a default model they have access to to Ralph Wiggum Loop, we
> need them to assign a default model to sentinel […] so a fresh
> context AI model can review the code right? Just as sentinel does
> already?"

> "Strategy A! Will this also update my sentinel MCP on this mac? Or
> make a separate version for our OpenHands server? Either or doesn't
> matter so long as it still works on both and does what I need."

### 1.2 Why this matters now

- **Cost-shift**: Every Sentinel review costs LLM tokens. Today every
  PocketHands user's review tokens come out of the operator's
  personal account. This is the same class of bug as the Ralph
  multi-model PRD addresses — both fixed via "user brings their own
  key", just for a different consumer.
- **Security boundary**: User A's diff + their secrets + their build
  output are all packed into a review-prompt body. Sending that to
  user B's LLM provider would be a privacy violation; even sending it
  to a SHARED OpenAI account muddies the per-user data-flow story.
  Per-user provider rows make the per-user data flow explicit and
  auditable.
- **Operator sanity**: Joseph already has a working Mac Sentinel that
  he relies on. Any fix that requires him to migrate, re-key, or
  reconfigure is a non-starter. The fix must be invisible on his
  install.

### 1.3 Why this is parallel to (not duplicative of) the Ralph multi-model PRD

`POCKETHANDS_RALPH_MULTI_MODEL_RUNNER.md` (queue position 6) adds
**"Default Ralph Wiggums Loop Model"** — the model that drives
Ralph's autonomous build loop. This PRD adds **"Default Sentinel
Review Model"** — the model that reviews Ralph's diffs after each
iter. Different consumer, same data model (`LlmProfile`), same UX
pattern, same per-user isolation guarantees. The two settings live
side-by-side on the LLM Profiles screen.

A user might pick:
- A cheap fast model (`gpt-4o-mini`) for Ralph's main loop, because
  it makes many calls per minute.
- A stronger reviewing model (`claude-opus-4` or `gpt-5`) for
  Sentinel, because reviews are infrequent and you want sharp eyes.

The two settings are independent. They can be the same profile, or
different. The user chooses.

---

## 2. Scope

### 2.1 In scope

1. **Sentinel schema migration**: add `users` table, add `user_id`
   FK column to `providers`, `models`, `projects`, `runs`,
   `findings`, `patches`, `role_assignments`, `finding_feedback`,
   `project_knowledge`. All new columns NULL-able for backwards
   compat with existing single-tenant data.
2. **Sentinel auth swap (opt-in)**: when
   `SENTINEL_MULTI_TENANT_MODE=1`, replace the single-bearer
   `auth.ts:36-49` plugin with JWT verification using
   `SENTINEL_JWT_PUBLIC_KEY` (RS256, same key PocketHands uses for
   OpenHands JWTs). When unset, keep the legacy bearer-token path.
3. **Tenant-scoped repos**: `ProviderRepo`, `ModelsRepo`,
   `ProjectsRepo`, `RunRepo`, `FindingsRepo`,
   `RoleAssignmentsRepo`, `FindingFeedbackRepo`,
   `ProjectKnowledgeRepo` gain a `userId` parameter (or
   `RepoScope` value object) threaded through every method;
   every SELECT/UPDATE/DELETE gains a `WHERE user_id = ?` clause.
4. **New `/v1/me/*` API endpoints**:
   - `GET    /v1/me/providers` — list caller's providers
   - `POST   /v1/me/providers` — create a provider
   - `GET    /v1/me/providers/:id`
   - `PATCH  /v1/me/providers/:id` — update (keys are write-only)
   - `DELETE /v1/me/providers/:id`
   - `POST   /v1/me/providers/:id/discover-models`
   - `POST   /v1/me/providers/:id/test-connection`
   - `POST   /v1/me/providers/:id/models/:modelId/set-default-global`
     (sets the caller's default, NOT the workspace's)
   - `GET    /v1/me/settings`, `PUT /v1/me/settings` — per-user
     defaults (defaults model name for orchestrator + subagent +
     review).
5. **Selection function tier-0 patch**: extend
   `pickProviderAndModel(projectId, deps)` to
   `pickProviderAndModel({projectId, userId}, deps)` and add a
   tier-0 user-profile lookup BEFORE the existing project/global
   tiers. In single-tenant mode `userId` is the synthetic
   `"__operator__"` user; in multi-tenant mode it's the JWT `sub`
   claim.
6. **PocketHands settings field**: add
   `default_sentinel_review_profile: string | null` to the
   PocketHands user settings (mirror of
   `default_ralph_runner_profile`).
7. **PocketHands UI tile**: a tile on the LLM Profiles screen
   exactly labelled **"Default Sentinel Review Model"** with helper
   text "Sentinel will use this model when reviewing your code.
   Defaults to your active profile.". Same widget shape as the
   Ralph tile.
8. **PocketHands → Sentinel sync**: when the user picks a profile
   (or changes their LLM profile that's currently linked), the
   PocketHands server calls Sentinel's `POST /v1/me/providers`
   (and `PUT /v1/me/settings`) to upsert the user's provider row
   and pin their default. The user never sees Sentinel's GUI; the
   sync happens server-side, transparently.
9. **MCP transport**: when a user's sandbox MCPs into Sentinel,
   the call carries the user's JWT (not a shared operator bearer).
   Concrete plumbing depends on
   `POCKETHANDS_MCP_PRIVACY_AND_ISOLATION.md` Phase 4 (per-user
   reconciler), so this PRD requires that work to be live first.

### 2.2 Out of scope (will NOT be done in this PRD)

- **Per-user envelope encryption.** Sentinel's existing workspace-
  wide `SENTINEL_SECRET_KEY` DEK is fine for v1. Isolation is
  enforced by row-level `user_id` filters, not by per-user keys.
  Recon notes this is the right v1 trade-off; layered encryption
  can land later if a threat model demands it.

- **Native Anthropic / Google provider clients.** Everything stays
  OpenAI-compatible through `services/providers/openai-client.ts`.
  Users who want native Anthropic auth flow can use OpenRouter or
  LiteLLM as a translator. Adding a native Anthropic client is a
  separate PRD if anyone asks for it.
- **Sentinel's own multi-tenant GUI**. We DO clone the existing
  `/providers` admin pages as `/me/providers` so a Sentinel admin
  can browse a user's rows (debugging), but PocketHands users
  never touch Sentinel's GUI directly — they configure via the
  PocketHands settings tile, and the PocketHands server pushes to
  Sentinel transparently. Cloning Sentinel's GUI is in scope only
  to the minimum needed for operator debugging.
- **Sentinel replacement**. We're enhancing Sentinel, not picking a
  different code-review engine.
- **Anything about the Mac install**. The Mac Sentinel install at
  `/Users/bigsms/src/Personal/Sentinal/` MUST keep working
  identically when `SENTINEL_MULTI_TENANT_MODE` is unset. No
  config-file changes required, no schema-migration required for
  the operator, no re-keying required. The operator's existing
  providers/models/projects/runs all stay intact (the new
  `user_id` columns are NULL, which the picker interprets as the
  synthetic `__operator__` user; see §5).

### 2.3 Goals (must)

- **G1**. A PocketHands user logs in with GitHub, opens Settings
  → LLM Profiles, picks their model under
  **"Default Sentinel Review Model"**, and from that point every
  `sentinel_review` call from their sandbox uses their model and
  their API key. Zero operator intervention.
- **G2**. Two users using PocketHands at the same time hit two
  different LLM accounts for their reviews. Neither can read the
  other's providers, models, projects, runs, findings, or feedback.
  Sentinel admin can audit isolation via row-level `user_id`
  inspection in the DB.
- **G3**. The Mac install continues to work without any operator
  action — open Cursor, call `sentinel_review`, everything
  behaves exactly as before, against the operator's existing
  provider rows (now implicitly owned by the synthetic
  `__operator__` user).
- **G4**. Schema is forward-only and reversible only via a fresh
  DB. The migration appends columns; never drops or rewrites
  existing data. Single-tenant rows survive untouched (their
  `user_id` column is NULL).
- **G5**. PocketHands → Sentinel sync is idempotent. Re-pushing
  the same profile is a no-op. Sync failures don't block the
  PocketHands UI; they surface in a "Sentinel sync status" pill
  on the settings tile.
- **G6**. The MCP review call carries the caller's identity all
  the way down. By the time `pickProviderAndModel` runs, it knows
  exactly which user's provider rows to consider. No leakage
  across users.

### 2.4 Non-goals (won't)

- **N1**. Cross-user collaboration on the same Sentinel project.
  v1 strictly assumes 1 user = 1 project namespace. Shared
  projects are a v2 PRD if anyone asks.
- **N2**. A PocketHands UI for editing Sentinel-specific things
  beyond model selection (e.g. tweaking review mode, role
  bindings, knowledge notes). Those stay in Sentinel's GUI;
  power users hit Sentinel directly with their JWT.
- **N3**. Migrating the operator's existing single-tenant data
  into a "Joseph" user row. The operator stays as the synthetic
  `__operator__` user forever. If commercial users multiply,
  Joseph can opt into being a regular user later — separate PRD.

---

## 3. Architecture

### 3.1 Two-mode flag

```
SENTINEL_MULTI_TENANT_MODE = 0 (default)    →  Mac install behaviour
                            = 1             →  WSL/Docker install for PocketHands
```

The flag governs **three** behaviours:

| Behaviour | Mode 0 (legacy) | Mode 1 (multi-tenant) |
|---|---|---|
| Auth plugin | Single global bearer (`SENTINEL_API_TOKEN`) constant-time compare | RS256 JWT verify against `SENTINEL_JWT_PUBLIC_KEY`, `req.user = { id, login }` from `sub` + `login` claims |
| Repo scope | `WHERE user_id IS NULL OR user_id = '__operator__'` (sees both pre-migration NULL rows AND any explicit operator rows) | `WHERE user_id = $req.user.id` |
| `pickProviderAndModel` userId | `'__operator__'` constant | JWT `sub` |

The two modes share **the same database schema and the same code
paths** — they differ only in (a) the auth plugin selection at boot
and (b) how `userId` is sourced for queries. This keeps Sentinel as
one binary, one codebase, two operating modes.

### 3.2 The PocketHands → Sentinel sync flow

```
┌─────────────────── PocketHands app ──────────────────────┐
│ User: Settings → LLM Profiles                            │
│ Picks "Default Sentinel Review Model" → "GPT-4o (mine)"  │
│ Flutter: PUT /api/v1/settings                            │
│         { default_sentinel_review_profile: "gpt-4o" }    │
└─────────────────────────┬────────────────────────────────┘
                          ↓
┌─────────────────── PocketHands server ───────────────────┐
│ overlay route saves the field, then triggers sync:       │
│ 1. Read user's `LlmProfile` "gpt-4o"                     │
│      → { model, base_url, api_key }                      │
│ 2. Mint user JWT for Sentinel (same key, sentinel-aud)   │
│ 3. POST https://sentinel.../v1/me/providers              │
│      Authorization: Bearer <user-sentinel-jwt>           │
│      { name: "pockethands:gpt-4o",                       │
│        baseUrl: <profile.base_url>,                      │
│        apiToken: <profile.api_key>,                      │
│        kind: "openai_compatible",                        │
│        models: [{ name: <profile.model>, ... }],         │
│        setAsUserDefault: true }                          │
│ 4. PUT https://sentinel.../v1/me/settings                │
│      { default_model_name: <profile.model> }             │
│ 5. Record sync result on user's settings.json:           │
│      sentinel_sync: { ok: true/false, last_at, error? }  │
└──────────────────────────────────────────────────────────┘
                          ↓
┌─────────────────── Sentinel (multi-tenant) ──────────────┐
│ JWT-auth plugin extracts user.id = "github:1234567"      │
│ Upsert providers row { user_id, name, base_url, ... }    │
│ Encrypted token via existing Vault, same DEK             │
└──────────────────────────────────────────────────────────┘
                          ↓
─── Later, when a Ralph iter calls sentinel_review ────────
                          ↓
┌─────────────────── MCP path ─────────────────────────────┐
│ User's sandbox MCPs into Sentinel with same user JWT     │
│ Sentinel: pickProviderAndModel({ projectId, userId },…)  │
│   tier-0: user-bound provider → "pockethands:gpt-4o"     │
│   → decrypt API key via Vault                            │
│   → createProviderClient({ baseUrl, apiKey, ... })       │
│   → review runs against user's GPT-4o, billed to user    │
└──────────────────────────────────────────────────────────┘
```

The PocketHands user never touches Sentinel's GUI for routine
use. Operators can still hit Sentinel's existing GUI with the
operator JWT (or in legacy mode, the bearer token) to debug.

### 3.3 What stays the same

- Sentinel's review engine. Same orchestrator, same subagents,
  same review modes (quick / thorough / security / release_gate).
- Sentinel's vault (`services/secrets/vault.ts`). Same DEK, same
  AES-256-GCM, same envelope format. The vault doesn't care that
  there are now per-user provider rows — it just encrypts/decrypts
  blobs by row ID.
- Sentinel's MCP tool surface (`apps/mcp/src/tools.ts`). The 17
  tools all stay; their input schemas don't change. The only
  difference is that calls now carry a JWT bearer instead of a
  global shared token.
- Sentinel's existing GUI for power users. The `/providers` and
  `/projects` admin pages still exist; in multi-tenant mode they
  show ONLY the caller's rows (just like `/me/providers`). In
  legacy mode they show everything.

### 3.4 What's new

| New surface | Lives in | Purpose |
|---|---|---|
| `users` table | `apps/core/src/db/schema.ts` | Maps PocketHands user identity to a stable Sentinel user_id |
| `user_id` columns on 8 tables | same | Per-user row isolation |
| JWT auth plugin | `apps/core/src/http/plugins/auth.ts` | Mode-1 replacement for bearer check |
| `RepoScope` value object | `apps/core/src/db/repo-scope.ts` (new) | Threaded through every repo method in mode 1 |
| `/v1/me/*` routes | `apps/core/src/http/routes/me.ts` (new) | Self-service provider + settings management |
| `pickProviderAndModel` tier-0 | `services/engine/production-engine-factory.ts` | User-profile lookup before existing tiers |
| PocketHands settings field | OH overlay settings model | `default_sentinel_review_profile` |
| PocketHands UI tile | `pockethands/lib/features/settings/llm_profiles/llm_profiles_screen.dart` | "Default Sentinel Review Model" |
| Sync service | `.pockethands-patches/v0/openhands/server/sentinel_sync/` (new) | Push profile to Sentinel on change |
| Sync MCP credential | OH per-user state | The user's Sentinel JWT for MCP calls |

---

## 4. Phase 0 — Pre-flight checks

Before any code lands, verify these seams haven't bit-rotted since
the recon (file paths + line numbers may have drifted):

- **PF1**. `services/engine/production-engine-factory.ts` still
  has `pickProviderAndModel(projectId, deps)` returning a
  `Selection`. (Today: lines 202-267.)
- **PF2**. `db/schema.ts` still has the `providers`, `models`,
  `projects`, `runs`, `findings`, `patches`, `role_assignments`,
  `finding_feedback`, `project_knowledge` tables with no
  `user_id` column. (Today: confirmed via `rg`.)
- **PF3**. `http/plugins/auth.ts` still does
  `crypto.timingSafeEqual(headerToken, expected)` against
  `SENTINEL_API_TOKEN`. (Today: lines 36-49.)
- **PF4**. `services/secrets/vault.ts` exposes
  `encrypt(plaintext)` and `decrypt(ciphertext)` and reads its
  key from `SENTINEL_SECRET_KEY` at module load. (Today: lines
  9-58.)
- **PF5**. `apps/mcp/src/core-client.ts` sends the bearer from
  `SENTINEL_API_TOKEN` on every call. (Today: confirmed.)
- **PF6**. `pockethands/lib/features/settings/llm_profiles/`
  hosts `llm_profiles_screen.dart` and the file is the natural
  home for the new tile next to the (also-new-in-flight)
  "Default Ralph Wiggums Loop Model" tile.
- **PF7**. `POCKETHANDS_MCP_PRIVACY_AND_ISOLATION.md` Phase 4
  (per-user MCP reconciler) has shipped — without it, every
  user's sandbox shares one global MCP set and we can't thread
  per-user JWTs into the Sentinel MCP call. **If not yet
  shipped, raise `RALPH_QUESTION` and stop.**

If any of PF1–PF7 has bit-rotted, raise `RALPH_QUESTION` rather
than papering over the drift.

---

## 5. Phase 1 — Schema migration + tenant-scoped repos

### 5.1 New `users` table

`apps/core/src/db/schema.ts`:

```ts
export const users = sqliteTable('users', {
  id: text('id').primaryKey(),                       // 'github:1234567' OR '__operator__'
  externalId: text('external_id'),                   // GitHub login or null for __operator__
  source: text('source').notNull().default('pockethands'),  // 'pockethands' | 'operator'
  createdAt: integer('created_at', { mode: 'timestamp_ms' }).notNull().$defaultFn(() => new Date()),
  updatedAt: integer('updated_at', { mode: 'timestamp_ms' }).notNull().$defaultFn(() => new Date()),
});
```

The synthetic operator user is inserted as part of the migration:

```sql
INSERT INTO users (id, external_id, source, created_at, updated_at)
VALUES ('__operator__', NULL, 'operator', strftime('%s','now')*1000, strftime('%s','now')*1000);
```

### 5.2 New `user_id` columns

Eight tables get a `user_id text references users(id) on delete cascade` column. All NULL-able for backwards compat:

```ts
// providers
userId: text('user_id').references(() => users.id, { onDelete: 'cascade' }),
// models — inherits userId from its parent provider via JOIN; do NOT duplicate on this table (avoid drift). Filter by JOIN providers.user_id.
// projects
userId: text('user_id').references(() => users.id, { onDelete: 'cascade' }),
// runs — denormalized for fast scoping queries (one project may move owners later)
userId: text('user_id').references(() => users.id, { onDelete: 'cascade' }),
// findings — denormalized for index efficiency
userId: text('user_id').references(() => users.id, { onDelete: 'cascade' }),
// patches — denormalized
userId: text('user_id').references(() => users.id, { onDelete: 'cascade' }),
// role_assignments
userId: text('user_id').references(() => users.id, { onDelete: 'cascade' }),
// finding_feedback
userId: text('user_id').references(() => users.id, { onDelete: 'cascade' }),
// project_knowledge
userId: text('user_id').references(() => users.id, { onDelete: 'cascade' }),
```

**Why denormalize `user_id` on `runs`/`findings`/`patches`** rather than always JOIN-ing through `projects`? Two reasons: (a) the hot-path query is `SELECT * FROM findings WHERE user_id = ? AND ...` and an index on `user_id` is much cheaper than a JOIN every time; (b) future support for `projects.transferOwnership(newUserId)` becomes easier when the historical runs keep their original `user_id` (forensics).

### 5.3 Drizzle migration

`apps/core/drizzle/migrations/000X_multi_tenant.sql` (auto-
generated, then hand-tweaked to add the operator-user backfill):

```sql
-- New users table
CREATE TABLE IF NOT EXISTS users (
  id TEXT PRIMARY KEY,
  external_id TEXT,
  source TEXT NOT NULL DEFAULT 'pockethands',
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL
);

-- Synthetic operator user (idempotent)
INSERT OR IGNORE INTO users (id, external_id, source, created_at, updated_at)
VALUES ('__operator__', NULL, 'operator',
        CAST(strftime('%s','now')*1000 AS INTEGER),
        CAST(strftime('%s','now')*1000 AS INTEGER));

-- Add user_id columns (all NULL-able)
ALTER TABLE providers          ADD COLUMN user_id TEXT REFERENCES users(id) ON DELETE CASCADE;
ALTER TABLE projects           ADD COLUMN user_id TEXT REFERENCES users(id) ON DELETE CASCADE;
ALTER TABLE runs               ADD COLUMN user_id TEXT REFERENCES users(id) ON DELETE CASCADE;
ALTER TABLE findings           ADD COLUMN user_id TEXT REFERENCES users(id) ON DELETE CASCADE;
ALTER TABLE patches            ADD COLUMN user_id TEXT REFERENCES users(id) ON DELETE CASCADE;
ALTER TABLE role_assignments   ADD COLUMN user_id TEXT REFERENCES users(id) ON DELETE CASCADE;
ALTER TABLE finding_feedback   ADD COLUMN user_id TEXT REFERENCES users(id) ON DELETE CASCADE;
ALTER TABLE project_knowledge  ADD COLUMN user_id TEXT REFERENCES users(id) ON DELETE CASCADE;

-- Indexes for the hot-path scoped queries
CREATE INDEX IF NOT EXISTS providers_user_idx          ON providers(user_id);
CREATE INDEX IF NOT EXISTS projects_user_idx           ON projects(user_id);
CREATE INDEX IF NOT EXISTS runs_user_idx               ON runs(user_id);
CREATE INDEX IF NOT EXISTS findings_user_idx           ON findings(user_id);
CREATE INDEX IF NOT EXISTS patches_user_idx            ON patches(user_id);
CREATE INDEX IF NOT EXISTS role_assignments_user_idx   ON role_assignments(user_id);
CREATE INDEX IF NOT EXISTS finding_feedback_user_idx   ON finding_feedback(user_id);
CREATE INDEX IF NOT EXISTS project_knowledge_user_idx  ON project_knowledge(user_id);

-- Drop the old global-UNIQUE constraint on providers.name; replace
-- with composite UNIQUE(user_id, name). NULL user_id is treated as
-- a distinct value by SQLite, so the operator's NULL-user rows do
-- NOT collide with each other (existing behaviour preserved).
DROP INDEX IF EXISTS providers_name_unique;
CREATE UNIQUE INDEX providers_user_name_unique ON providers(user_id, name);
```

**Critical migration behaviour:**
- Existing rows have `user_id = NULL`. The mode-0 repo scope reads
  `WHERE user_id IS NULL OR user_id = '__operator__'` so the
  operator's Mac install continues to see all pre-existing rows
  AND any new ones created against the synthetic operator user.
- Existing rows are NOT backfilled to `'__operator__'`. We leave
  them NULL deliberately so a rollback (dropping the new columns)
  is straightforward. The repo-scope predicate handles both.

### 5.4 `RepoScope` value object

`apps/core/src/db/repo-scope.ts` (new):

```ts
export interface RepoScope {
  /** The caller's user id. In multi-tenant mode this is the JWT
   *  `sub` claim; in single-tenant mode it is the literal string
   *  `'__operator__'`. */
  readonly userId: string;
  /** True when running in multi-tenant mode. Used by repos to
   *  decide whether to apply the legacy NULL-tolerant predicate
   *  or the strict user_id-equals predicate. */
  readonly multiTenant: boolean;
}

/** Legacy mode-0 scope — sees both NULL-user rows and the
 *  synthetic operator user's rows. */
export const OPERATOR_SCOPE: RepoScope = {
  userId: '__operator__',
  multiTenant: false,
};
```

### 5.5 Tenant-scoped repos

Every repo gains a `scope: RepoScope` parameter. Example for
`ProviderRepo`:

```ts
class ProviderRepo {
  constructor(private db: Db, private vault: Vault) {}

  list(scope: RepoScope): ProviderRow[] {
    if (scope.multiTenant) {
      return this.db.select().from(providers).where(eq(providers.userId, scope.userId)).all();
    }
    return this.db.select().from(providers)
      .where(or(isNull(providers.userId), eq(providers.userId, '__operator__')))
      .all();
  }

  get(id: string, scope: RepoScope): ProviderRow | null {
    const row = this.db.select().from(providers).where(eq(providers.id, id)).get();
    if (!row) return null;
    return this.matchesScope(row, scope) ? row : null;   // returns null on cross-tenant access
  }

  // … similar pattern for create/update/delete/discoverModels/etc.
}
```

The same pattern applies to `ProjectsRepo`, `RunRepo`,
`FindingsRepo`, `RoleAssignmentsRepo`, `FindingFeedbackRepo`,
`ProjectKnowledgeRepo`. **No service method can be called without
a scope** — at the application/service layer, the `RepoScope` is
constructed once per request (from `req.user`) and passed down.

### 5.6 Models table — JOIN-scoped

`models` does NOT get its own `user_id` column. Its rows are
scoped through `providers.user_id` via JOIN. This keeps `models`
small + avoids drift when a provider's user_id changes. Every
`ModelsRepo` query JOINs `providers` and applies the scope to the
provider's `user_id`.

### 5.7 Backwards compat — single-tenant mode

In mode 0:
- `RepoScope = OPERATOR_SCOPE` (no JWT verify).
- `list()` includes rows with `user_id IS NULL` AND
  `user_id = '__operator__'`.
- New writes via the old `/v1/providers` routes set
  `user_id = '__operator__'` (newly created rows are explicitly
  owned by the operator).
- Existing pre-migration rows stay NULL forever (we never backfill
  them). Both rows show up in the operator's view.

### 5.8 Migration safety

- **Always run a `cp ./data/sentinel.db ./data/sentinel.db.bak-pre-mt`
  before applying.** The migration script's first action is to take
  this snapshot if it's missing.
- The migration is **forward-only**. Rollback path is "restore from
  `.bak-pre-mt`". The ADD COLUMNs cannot be cleanly dropped from
  SQLite without a table-rebuild dance, which is not worth
  scripting for a one-way migration.
- On the Mac, applying the migration is a no-op-for-the-user
  event: the new columns are NULL on every existing row, and
  the mode-0 repo scope sees them just fine. The operator runs
  `npm run db:migrate` once and never thinks about it again.

---

## 6. Phase 2 — JWT auth, /v1/me routes, selection function tier-0

### 6.1 JWT auth plugin (mode 1)

`apps/core/src/http/plugins/auth.ts`:

```ts
export const buildAuthPlugin: FastifyPluginAsync = async (app) => {
  const multi = process.env.SENTINEL_MULTI_TENANT_MODE === '1';
  if (!multi) {
    // Legacy bearer compare — unchanged.
    app.addHook('onRequest', legacyBearerCheck);
    return;
  }
  // Multi-tenant: verify JWT, attach req.user.
  const publicKeyPem = mustEnv('SENTINEL_JWT_PUBLIC_KEY');
  const audience = process.env.SENTINEL_JWT_AUDIENCE ?? 'sentinel';
  app.addHook('onRequest', async (req, reply) => {
    if (isPublicRoute(req)) return;             // /healthz, /readyz etc.
    const auth = req.headers.authorization;
    if (!auth?.startsWith('Bearer ')) {
      return reply.code(401).send({ error: 'missing_jwt' });
    }
    try {
      const payload = await verifyJwt(auth.slice(7), publicKeyPem, { audience });
      // PocketHands JWTs have `sub` = "github:<id>" and `login` = github login.
      req.user = { id: payload.sub, login: payload.login };
    } catch (e) {
      req.log.warn({ err: e }, 'jwt verify failed');
      return reply.code(401).send({ error: 'invalid_jwt' });
    }
    // First-time-seen: lazy-insert into users table.
    await upsertUser(req.user.id, req.user.login);
  });
};
```

PocketHands' overlay already mints RS256 JWTs with `sub: github:<id>`
for its own OpenHands API. Sentinel re-uses the **same public key** so
no second key-distribution problem exists. The `audience` claim is
checked so a PocketHands JWT can't be replayed against a non-Sentinel
service (and vice-versa).

### 6.2 `req.user` plumbing → `RepoScope`

Every route handler that takes a `req` builds its scope:

```ts
function scopeFromReq(req: FastifyRequest): RepoScope {
  if (process.env.SENTINEL_MULTI_TENANT_MODE === '1') {
    return { userId: req.user.id, multiTenant: true };
  }
  return OPERATOR_SCOPE;
}
```

Service constructors take a scope-builder rather than a scope
directly — that way services can be instantiated once and used
across requests.

### 6.3 New `/v1/me/*` routes

`apps/core/src/http/routes/me.ts` (new):

```ts
export const meRoutes: FastifyPluginAsync = async (app) => {
  app.get('/v1/me/providers', async (req) =>
    providersService.list(scopeFromReq(req)));

  app.post('/v1/me/providers', async (req) => {
    const body = createProviderSchema.parse(req.body);
    return providersService.create(scopeFromReq(req), body);
  });

  app.get('/v1/me/providers/:id', async (req) =>
    providersService.get(req.params.id, scopeFromReq(req)));

  app.patch('/v1/me/providers/:id', async (req) =>
    providersService.update(req.params.id, scopeFromReq(req), req.body));

  app.delete('/v1/me/providers/:id', async (req) =>
    providersService.delete(req.params.id, scopeFromReq(req)));

  app.post('/v1/me/providers/:id/discover-models', async (req) =>
    providersService.discoverModels(req.params.id, scopeFromReq(req)));

  app.post('/v1/me/providers/:id/test-connection', async (req) =>
    providersService.testConnection(req.params.id, scopeFromReq(req)));

  app.post('/v1/me/providers/:providerId/models/:modelId/set-default', async (req) =>
    modelsService.setUserDefault(req.params.modelId, scopeFromReq(req)));

  app.get('/v1/me/settings', async (req) =>
    settingsService.getUserSettings(scopeFromReq(req)));

  app.put('/v1/me/settings', async (req) =>
    settingsService.putUserSettings(scopeFromReq(req), req.body));
};
```

All `/v1/me/*` routes ONLY work in mode 1. In mode 0 they 404
(the routes aren't even registered). Mode 0 power users keep
using the existing global routes.

### 6.4 Existing `/v1/providers` routes — both modes

The existing global `/v1/providers` routes stay. In mode 1, they
filter by `req.user.id` automatically (because every service call
threads `scopeFromReq`). In mode 0, they apply the legacy
NULL-tolerant predicate. **The existing GUI continues to work
unchanged** — in mode 1, the operator-or-user only ever sees
their own providers because the repo scope filters everything.

### 6.5 `pickProviderAndModel` tier-0 patch

`services/engine/production-engine-factory.ts` — the key change.
Today (sketch):

```ts
async function pickProviderAndModel(projectId: string, deps: Deps): Promise<Selection> {
  // tier-1: project-pinned model
  const pinned = await deps.projects.getDefaultModel(projectId);
  if (pinned) return materialize(pinned);
  // tier-2: workspace-global default
  const global = await deps.models.getGlobalDefault();
  if (global) return materialize(global);
  throw new SentinelError('NO_PROVIDER_CONFIGURED');
}
```

After:

```ts
async function pickProviderAndModel(
  ctx: { projectId: string; scope: RepoScope },
  deps: Deps,
): Promise<Selection> {
  const { projectId, scope } = ctx;
  // tier-0 (NEW): user-level default — the model the caller pinned
  // via `/v1/me/settings.default_model_name`.
  const userDefault = await deps.users.getDefaultModel(scope.userId);
  if (userDefault) return materialize(userDefault);
  // tier-1: project-pinned model (now scoped — projects.user_id = scope.userId)
  const pinned = await deps.projects.getDefaultModel(projectId, scope);
  if (pinned) return materialize(pinned);
  // tier-2: workspace-global default (legacy mode only — in mode 1
  // this returns null because providers.user_id wouldn't match).
  const global = await deps.models.getGlobalDefault(scope);
  if (global) return materialize(global);
  throw new SentinelError('NO_PROVIDER_CONFIGURED');
}
```

The caller (the runs service) builds `ctx` from the request's
`scopeFromReq` and the run's `projectId`. The MCP layer does the
same — see §7.

### 6.6 Things that DON'T change in Phase 2

- The vault. Per-row encryption with the global DEK is fine.
- The Prompt-Builder. It doesn't know about users; it gets given
  a `RunContext` with whatever provider client it needs.
- The review-mode-resolver. Same logic, just scoped via the repos.
- The 17 MCP tool surfaces. Same input schemas, same outputs.

---

## 7. Phase 3 — PocketHands UI tile + sync + MCP transport

### 7.1 PocketHands settings field

OH overlay user-settings model gets a new optional field:

```python
# .pockethands-patches/v0/openhands/server/settings/schema.py
class UserSettings(BaseModel):
    default_ralph_runner_profile: str | None = None
    default_sentinel_review_profile: str | None = None   # NEW
    sentinel_sync: SentinelSyncStatus | None = None      # NEW (last-sync record)

class SentinelSyncStatus(BaseModel):
    ok: bool
    last_at: datetime
    error: str | None = None
```

### 7.2 PocketHands UI tile

`pockethands/lib/features/settings/llm_profiles/llm_profiles_screen.dart`:
add a tile directly below the (newly-arrived in
`POCKETHANDS_RALPH_MULTI_MODEL_RUNNER.md`) Ralph tile:

```dart
SettingsTile(
  key: const ValueKey('default_sentinel_review_profile_tile'),
  title: const Text('Default Sentinel Review Model'),
  subtitle: Text(
    selected == null
      ? 'Not configured — Sentinel will fall back to the operator default.'
      : 'Reviews use ${selected.model} via ${selected.baseUrlPretty}.',
  ),
  leading: const Icon(Icons.policy_outlined),
  trailing: const Icon(Icons.chevron_right),
  onTap: () => _pickProfileForSentinel(context, ref),
),
```

The picker shows the user's `LlmProfile` list (same widget used
for the Ralph picker). Selecting a profile triggers `PUT
/api/v1/settings` with `default_sentinel_review_profile: <name>`.

Below the tile, a small status chip surfaces
`settings.sentinel_sync`:

- 🟢 "Synced 2 min ago"
- 🟠 "Sync pending"
- 🔴 "Sync failed — tap to retry" (with the actual error in a
  tooltip)

### 7.3 PocketHands → Sentinel sync service
