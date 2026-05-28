# PocketHands — Community MCP Catalog Flutter UI

> **Status:** Draft for Ralph (queued 2026-05-25, immediately after
> the server-side `POCKETHANDS_COMMUNITY_MCP_CATALOG.md` PRD).
> **Scope:** Flutter app screens + services that consume the server
> API built by the sibling PRD. Lets users submit MCPs, track their
> own submissions, and (if admin) review/approve/reject pending
> submissions — all from inside the PocketHands app.
> **Depends on:** `POCKETHANDS_COMMUNITY_MCP_CATALOG.md` server PRD
> must be fully merged + deployed FIRST. The user-facing endpoints
> referenced here (`/api/users/me/mcp-community/...`) and admin
> endpoints (`/api/v1/admin/mcp-community/...`) must respond live.
> **Working directory:** `pockethands/lib/` (REAL Flutter source —
> NOT `.pockethands-patches/v0/`). UI work happens directly on
> Flutter source per AGENTS.md rule 1 ("Mac repo holds Flutter +
> patch overlays only").
> **Test directory:** `pockethands/test/features/settings/mcp_community/`
> (new) — Flutter `flutter_test` unit + widget tests.

---

## §0 — What "done" looks like

When this PRD is fully merged + a debug build is installed on the
emulator + the user is signed in as `joseph-lewis` against the live
server with `OH_MCP_COMMUNITY_SUBMITTERS=joseph-lewis,iworkr`, the
user can:

1. From **Settings → MCP Catalog**, see a new pill-button at the top
   of the screen labelled "🌐 Community" (or similar) that routes to
   the Community Catalog screen.
2. On the **Community Catalog screen**, see three tabs / sections:
   - **Browse** — approved community MCPs (already in the global
     catalog; this overlaps with the existing MCP Catalog screen but
     filters to "community-submitted" only via a tag/metadata field —
     for v1 we'll skip this and let the existing screen show all).
   - **My Submissions** — submissions THIS user has made, with
     status badges (pending / approved / rejected / withdrawn).
     Tapping one opens detail.
   - **Submit New** — a form to submit a new MCP YAML.
3. **Submit New** form: name, image, port, description (multiline),
   isolation category dropdown (A/B/C — D is server-blocked),
   per-user resource template (string), optional env-passthrough
   (chips), optional volumes (chips), optional command (multi-line),
   optional healthcheck. The form renders a live YAML preview at the
   bottom so the user sees what's actually being submitted. A
   "Submit for Review" button validates locally (basic shape only)
   then POSTs.
4. **My Submissions detail screen**: shows the full submission YAML
   (read-only, monospace), status, submitted-at, reviewed-at (if
   any), reviewer (if any), review notes (rejection reason / approval
   comment). If status is `pending`, a "Withdraw" button is shown
   (with confirm dialog).
5. **Admin Review screen** (only visible if the signed-in user is in
   the server's `OH_ADMIN_USER_SAFE_IDS` allowlist — discovered via
   a new `GET /api/users/me/is-admin` endpoint OR by detecting
   non-403 on the admin list endpoint): lists ALL pending
   submissions across all users. Tapping a row opens a detail screen
   with the YAML, submitter info, and Approve / Reject buttons.
   Reject prompts for a reason via a dialog.
6. On a successful submission, the user lands back on **My
   Submissions** with the new row visible at the top (pull-to-refresh
   also re-fetches).
7. All screens handle these states gracefully: loading (spinner),
   empty (illustrated empty-state), error (banner with retry), 401
   (route to sign-in), 403 (friendly "not enabled for your account"
   message with link to the closed-beta-request form — out of scope).

---

## §1 — Why this exists (commercial context)

The sibling server PRD ships the API for community MCP submissions.
**Without this UI PRD, no one will actually use it** — the whole
point of PocketHands is that it's a mobile app. A `curl`-only feature
is not a commercial feature.

This PRD is the user-facing surface that turns the server API into
a real product feature. It's gated to the same closed-beta allowlist
(`OH_MCP_COMMUNITY_SUBMITTERS`) on the server side — users not in
the allowlist see the Browse tab + read-only "feature coming soon"
copy on the Submit tab.

---

## §2 — Architecture (Flutter conventions)

### 2.1 Where files go

Follow the existing pattern in `pockethands/lib/features/settings/`:

```
pockethands/lib/features/settings/mcp_community/
  mcp_community_screen.dart             # Top-level screen with tabs
  mcp_community_service.dart            # API client (all 7 endpoints)
  mcp_community_state.dart              # Riverpod state notifiers
  models/
    community_submission.dart           # CommunitySubmission dataclass
    submission_status.dart              # enum
  widgets/
    submission_card.dart                # Card widget for the list
    submission_status_badge.dart        # Coloured pill (pending=orange, approved=green, etc.)
    yaml_preview.dart                   # Monospace read-only YAML viewer
    yaml_form_builder.dart              # The form that builds yaml_body
  screens/
    my_submissions_screen.dart
    submission_detail_screen.dart
    submit_new_screen.dart
    admin_review_screen.dart
    admin_submission_detail_screen.dart
```

### 2.2 State management — Riverpod

Use `flutter_riverpod` (already a dep — see `pubspec.yaml`). Mirror
the pattern in `mcp_catalog_screen.dart`:
- `StateNotifier<CommunitySubmissionListState>` for the list screens
- `AsyncValue` for one-shot fetches (submission detail)
- `FutureProvider.family<Submission, String>` keyed on submission id

### 2.3 API client

`mcp_community_service.dart` exposes one method per endpoint, all
using the existing `ApiClient` from `core/api/api_client.dart` (the
same one `mcp_catalog_service.dart` uses). It auto-attaches the
Bearer JWT from `ServerConfig`.

### 2.4 Routes

Add these to `app.dart`'s route table (look for the existing
`mcp_catalog` route registration as the model):

| Path | Screen |
|---|---|
| `/settings/mcp-community` | `McpCommunityScreen` (tabbed shell) |
| `/settings/mcp-community/submit` | `SubmitNewScreen` |
| `/settings/mcp-community/submissions/:id` | `SubmissionDetailScreen` |
| `/settings/mcp-community/admin` | `AdminReviewScreen` (gated) |
| `/settings/mcp-community/admin/:id` | `AdminSubmissionDetailScreen` |

### 2.5 Where the "Community" entry-point lives in the app

Add a tile on the existing MCP Catalog screen
(`pockethands/lib/features/settings/mcp_catalog/mcp_catalog_screen.dart`)
at the top, ABOVE the "Reload catalog" button. Style it as a
prominent ListTile or pill button with:
- Leading icon: `Icons.public` or `Icons.groups` (Material)
- Title: "Community Catalog"
- Subtitle: "Browse, submit, and review user-contributed MCPs"
- Trailing: chevron

This is the single discovery surface for the new feature. **Do NOT
add a separate top-level drawer entry** — keep it nested under the
MCP Catalog screen so the navigation stays clean.

### 2.6 Admin detection

The Flutter side does NOT have a built-in concept of "admin". To
discover whether the signed-in user is admin, the cleanest path is
to **probe the admin endpoint on screen open** — if `GET
/api/v1/admin/mcp-community/submissions` returns 200, show the
"Admin Review" tab; if 403, hide it. Cache the result for the
session in a `Provider<bool>` so we don't probe on every screen
navigation.

(Strictly speaking, the server-side PRD could have added a
`/api/users/me/is-admin` endpoint to make this cleaner. If Ralph
notices that during impl and the server-side endpoint exists, use
it. If not, the probe-on-open pattern is fine for v1 — the cost is
one extra API call on screen entry.)

---

## §3 — Screen designs (the actual UI work)

### 3.1 McpCommunityScreen — the tabbed shell

Three tabs along the top using `TabBar` + `TabBarView` (Material 3
style, matching the rest of the app):

1. **My Submissions** (default tab on open)
2. **Submit New**
3. **Admin Review** (only visible if admin probe returned 200)

AppBar title: "Community MCPs". Back arrow returns to MCP Catalog
screen.

### 3.2 My Submissions tab

- Calls `GET /api/users/me/mcp-community/submissions` on first load.
- Shows a `ListView.builder` of `SubmissionCard` widgets, newest
  first.
- Empty state: an illustration + "You haven't submitted any MCPs yet"
  + "Tap 'Submit New' to share your first MCP with the community".
- Pull-to-refresh re-fetches.
- Tap a card → routes to `/settings/mcp-community/submissions/:id`.
- 401 → show "Sign in required" with sign-in button.
- 403 → show "Community submissions aren't enabled for your account
  yet. (Closed beta — contact support to request access.)" — and
  the My Submissions list will be empty anyway (server-side filter).

### 3.3 SubmissionCard widget

A `Card` with:
- Leading: status badge (coloured pill, see §3.7)
- Title: the MCP name (monospace)
- Subtitle line 1: submitted-at relative ("3 hours ago")
- Subtitle line 2: review notes preview (one line, ellipsised) if
  any; otherwise the YAML's `description` field (one line)
- Trailing: chevron

### 3.4 Submit New tab

A `Form` with these inputs (in order, with helper text under each):

1. **Name** — TextFormField, validator: regex `^[a-z][a-z0-9_-]{1,30}$`
   (matches server's `NAME_RE`). Helper: "lowercase, alphanumeric +
   hyphens/underscores, 2–31 chars"
2. **Image** — TextFormField. Helper: "Docker image with explicit
   tag, e.g. `ghcr.io/me/my-mcp:0.1.0`. No `:latest`, no
   `built-locally` for community submissions."
3. **Port** — NumericField, validator: 1024–65535. Helper: "Port the
   MCP listens on inside its container"
4. **Description** — multiline TextFormField, min 20 chars max 200.
   Helper: "What does this MCP do? Reviewed by admins."
5. **Isolation category** — `DropdownButtonFormField<String>` with
   options A / B / C (not D — server blocks it). Helper text varies
   by category (paste from the existing catalog YAMLs):
   - A: "Shared container, per-user filesystem resource"
   - B: "Per-user-per-project container (like DBMCP)"
   - C: "Per-user container (like Playwright, Marionette)"
6. **Per-user resource type** — TextFormField. Helper: "e.g.
   `container_per_user`, `vault_dir`, `sqlite_file`"
7. **Per-user resource template** — TextFormField. Helper: "Use
   `${user_safe_id}` and (for category B) `${project_safe_id}` —
   e.g. `oh-mcp-my-mcp-${user_safe_id}`"
8. **Env passthrough** — `Wrap` of `InputChip`s with an "Add" pill
   that opens a small dialog to type a new var name. Validator on
   add: regex `^[A-Z][A-Z0-9_]*$`. Helper: "Environment variables
   your container needs (uppercase, e.g. `MY_API_TOKEN`)"
9. **Volumes** — same chip pattern. Helper: "Named volumes, e.g.
   `mympdata:/data/cache`. NO host paths."
10. **Healthcheck** (collapsible advanced section, collapsed by
    default) — three fields: test (CMD/CMD-SHELL + cmd), interval,
    timeout
11. **Command** (collapsible advanced) — multiline, one arg per line

Below the form: a **collapsible "YAML Preview"** panel showing the
serialised YAML that will be submitted. Toggles open by default. Use
a monospace font + syntax-highlighted (or just monospace plain — no
need to ship a YAML highlighter dependency).

Submit button: `ElevatedButton` at the bottom labelled "Submit for
Review". Disabled until validators pass.

On submit:
1. Show a `CircularProgressIndicator` overlay.
2. Serialise the form fields to the YAML body using
   `yaml_form_builder.dart`.
3. `POST /api/users/me/mcp-community/submissions` with `{yaml_body}`.
4. On 201 → SnackBar "Submitted! Admin will review shortly." → route
   to `/settings/mcp-community/submissions/:id` (the detail screen
   for the new submission).
5. On 422 → show the server's `errors` list in a Card above the
   form (each error as a red bullet).
6. On 409 (name collision) → SnackBar "An MCP named '<x>' already
   exists or is pending."
7. On 429 → SnackBar "You have too many pending submissions (3 max).
   Wait for review or withdraw one."
8. On 403 → SnackBar "Community submissions aren't enabled for your
   account yet (closed beta)."
9. On any 5xx → SnackBar "Server error, please try again."

### 3.5 SubmissionDetailScreen

- AppBar title: the MCP name
- Status badge prominently at top
- Submitted-at, reviewed-at, reviewer, review-notes (if any) shown
  as a metadata block
- YAML body shown read-only in a monospace `SelectableText` inside a
  `Card` (selectable so the user can copy if they want to re-submit
  a variant)
- "Withdraw" button at the bottom — ONLY shown if status is `pending`.
  Tapping it opens a confirm dialog "Withdraw this submission? You
  can resubmit later." → on confirm calls `DELETE
  /api/users/me/mcp-community/submissions/:id` → SnackBar + back to
  list.

### 3.6 AdminReviewScreen (admin only)

- AppBar title: "Pending Submissions"
- Filter chips at top: "Pending" (default), "All", "Approved",
  "Rejected", "Withdrawn"
- ListView of submission cards — but with an extra subtitle line
  showing the submitter's `user_safe_id` (admin needs to know who).
- Tap a row → `AdminSubmissionDetailScreen`.

### 3.7 SubmissionStatusBadge widget

Coloured pill with status text:
- `pending` — orange/amber
- `approved` — green
- `rejected` — red
- `withdrawn` — grey

Use Material colour roles (`colorScheme.errorContainer` etc.) so it
respects the user's theme (dark mode).

### 3.8 AdminSubmissionDetailScreen

Same layout as the user-facing SubmissionDetailScreen, but with:
- An extra metadata row at top: "Submitted by: <user_safe_id>"
- Two action buttons at the bottom (only if status=pending):
  - **Approve** (`FilledButton`, primary colour) — confirm dialog
    "Approve this MCP? It will become available to all users." → on
    confirm calls `POST /admin/.../approve` → SnackBar with the
    server's response (`reconciler_started: true`) → back to list.
  - **Reject** (`OutlinedButton` with red text) — opens a dialog with
    a multiline TextField for the rejection reason (required, min 10
    chars) → on confirm calls `POST /admin/.../reject` with the
    reason → SnackBar → back to list.

---

## §4 — yaml_form_builder.dart spec

This is the trickiest single file in the PRD. It takes the form
state and produces a YAML string the server will accept.

### Inputs (dart record / class)

```dart
class CommunityMcpFormData {
  final String name;
  final String image;
  final int port;
  final String description;
  final String category;          // 'A' | 'B' | 'C'
  final String resourceType;
  final String resourceTemplate;
  final List<String> envPassthrough;
  final List<String> volumes;
  final List<String>? command;     // null if collapsed
  final HealthcheckSpec? healthcheck;  // null if collapsed
}
```

### Output (YAML string)

Use the `yaml` package (already a dep — confirm in pubspec.yaml; if
not, add it). Build a `Map<String, dynamic>` and serialize via
`YamlWriter` (or fall back to hand-rolling, since YAML output is
trivial — strings + nested maps + lists).

**Example output for category C, no extras:**
```yaml
name: my-cool-mcp
image: ghcr.io/me/my-cool-mcp:0.1.0
port: 4500
description: A cool MCP that does X for Y users in their workflow.
isolation:
  category: C
  per_user_resource:
    type: container_per_user
    template: oh-mcp-my-cool-mcp-${user_safe_id}
```

### Edge cases

- Empty `command`, empty `healthcheck`, empty `env_passthrough`,
  empty `volumes` → DO NOT emit those keys (the server tolerates
  defaults).
- Strings containing special YAML chars (`:`, `#`, `'`) → quoted.
- The `${user_safe_id}` template substitution must be EMITTED
  LITERALLY — don't try to resolve it on the client.

---

## §5 — Tests

### 5.1 Unit tests (`flutter test`)

```
pockethands/test/features/settings/mcp_community/
  models/
    community_submission_test.dart      # JSON round-trip
  widgets/
    submission_status_badge_test.dart   # colour mapping per status
    submission_card_test.dart           # renders without overflow at 320px wide
  yaml_form_builder_test.dart           # form → YAML serialization
  mcp_community_service_test.dart       # mock dio, assert correct paths + headers
```

### 5.2 Widget tests for screens

Mock the service with a `FakeMcpCommunityService` and assert:
- My Submissions empty state renders
- My Submissions populated state renders 3 cards
- Submit form's validators fire (bad name, port out of range, etc.)
- Submit form's YAML preview updates as fields change
- Submit form disables submit button while invalid
- Submission detail shows Withdraw button when pending, hides it
  otherwise
- Admin review screen filter chips swap the list contents

### 5.3 NO integration tests in this PRD

The integration test (Marionette-driven end-to-end on emulator)
belongs to the E2E QA sweep PRD that already runs after this. No
need to duplicate it here.

---

## §6 — Implementation order

1. **Models + service** (`community_submission.dart`,
   `mcp_community_service.dart`) + their unit tests
2. **YAML form builder** (`yaml_form_builder.dart`) + unit tests
3. **Widgets** (`submission_card.dart`,
   `submission_status_badge.dart`, `yaml_preview.dart`) + widget
   tests
4. **State notifiers** (`mcp_community_state.dart`)
5. **My Submissions screen + Submission Detail screen** + widget
   tests
6. **Submit New screen** (the form) + widget tests
7. **Admin Review screen + Admin Detail screen** (with the probe)
   + widget tests
8. **Wire into MCP Catalog screen** (add the entry tile)
9. **Routes** in `app.dart`
10. **Sentinel review** — non-negotiable, ESPECIALLY for the form
    validation logic (security-sensitive: bad client validation can
    let users waste server validation cycles, though the server is
    authoritative)

---

## §7 — Existing patterns to mirror

When in doubt, copy the structure from these existing files (do NOT
copy code verbatim — adapt to the new domain):

| New file | Mirror the structure of |
|---|---|
| `mcp_community_screen.dart` | `mcp_catalog/mcp_catalog_screen.dart` |
| `mcp_community_service.dart` | `mcp_catalog/mcp_catalog_service.dart` |
| `submission_card.dart` | (none — new pattern, but look at how the catalog list items render) |
| `yaml_preview.dart` | (none — but `pockethands/lib/features/settings/system_prompt_screen.dart` has a read-only multiline pattern that's close) |

The existing code uses:
- `flutter_riverpod` for state
- `dio` for HTTP
- `freezed` for immutable dataclasses (some places — check
  `pubspec.yaml`; if not used here, plain classes with `==` overrides
  are fine)
- Material 3 (`useMaterial3: true` in theme)

---

## §8 — Mobile polish requirements

### 8.1 Phone viewport (the primary target)

All screens MUST work on a 360×640 logical pixel viewport (the
emulator's default Pixel 6 size — the actual viewport from §4 of the
E2E QA PRD). Specifically:

- Form fields stack vertically, never side-by-side
- No horizontal overflow at any field length
- The YAML preview panel collapses to a "tap to expand" tile when
  the form is the primary surface — otherwise it eats half the
  screen
- The chip rows (env passthrough, volumes) wrap to new lines
  gracefully (use `Wrap`, never `Row`)
- The submit button is reachable without losing form context (use
  a sticky `BottomAppBar` rather than scrolling)

### 8.2 Keyboard handling

- Form scrolls so the focused field is above the keyboard
  (`Scaffold` with `resizeToAvoidBottomInset: true` — the default,
  just don't override)
- "Next" / "Done" actions on the keyboard advance focus correctly
- Tapping outside a field dismisses the keyboard

### 8.3 Dark mode

- All status badges still legible against dark backgrounds
- The YAML preview's monospace background uses
  `Theme.of(context).colorScheme.surfaceContainerHighest`
- No hardcoded colours — use the theme everywhere

### 8.4 Empty / error states

- Empty My Submissions: illustration + helper text + a "Submit
  your first MCP" CTA button (deep-links to the Submit tab)
- 403 on Submit tab: friendly "closed beta" copy + (future) request-
  access link
- Network error: red banner at top with retry button
- 5xx: same as network error

---

## §9 — Done definition (Ralph's exit gate)

- [ ] All files under `pockethands/lib/features/settings/mcp_community/` exist
- [ ] All files under `pockethands/test/features/settings/mcp_community/` exist
- [ ] `flutter analyze` is clean (no warnings, no errors) for the new files
- [ ] `flutter test test/features/settings/mcp_community/` passes 100%
- [ ] Routes registered in `app.dart`
- [ ] Entry-point tile added to `mcp_catalog_screen.dart`
- [ ] No new lints introduced anywhere else in the codebase (run
      `flutter analyze` over the WHOLE project, compare with the
      pre-PRD baseline)
- [ ] App builds on Android (`flutter build apk --debug` succeeds)
- [ ] App builds on iOS (`flutter build ios --no-codesign` succeeds —
      this validates the iOS Pods integration didn't break)
- [ ] Sentinel review of the whole batch passed (findings triaged)
- [ ] `docs/POCKETHANDS_COMMUNITY_MCP_CATALOG_FLUTTER_UI.md` (this file)
      updated with a "## §11 — Implementation notes" appendix
      listing any deviations from the spec + rationale

---

## §10 — Manual smoke test (Joseph runs after Ralph finishes)

After Ralph completes, Joseph runs the app on emulator and:

1. Open the app, sign in if not already.
2. Settings → MCP Catalog → tap the new "Community Catalog" tile.
3. Tab to "Submit New", fill the form with a test MCP:
   - Name: `test-community-mcp-1`
   - Image: `ghcr.io/example/test:0.1.0`
   - Port: `4501`
   - Description: `A first community submission to test the flow.`
   - Category: C
   - Resource type: `container_per_user`
   - Template: `oh-mcp-test-community-mcp-1-${user_safe_id}`
4. Verify YAML preview matches expectations.
5. Tap "Submit for Review" → expect SnackBar success + route to
   detail.
6. Back to My Submissions → see the new row with `pending` badge.
7. (If admin) tab to Admin Review → see the same submission.
8. Tap it, tap Reject, type "test rejection — please ignore",
   confirm.
9. Back to My Submissions → see status flip to `rejected` with the
   note.
10. Tap the row → see the rejection reason in detail.
11. Resubmit with a slightly different name; this time Approve.
12. Verify the new MCP appears in the regular MCP Catalog screen as
    available to opt into.

---

## §11 — Implementation notes (Ralph appends here)

This appendix records the deviations and implementation-level decisions made
during the Ralph build cycle (iters 001-010, 2026-05-25). The PRD body
(§§0-10) remains the spec of record; the items below explain where the code
necessarily varies and why.

### 11.1 — YAML quoting rules extended beyond §4 edge-cases

§4 edge cases name only `:`, `#`, and `'` as triggers for string quoting.
The `yaml_form_builder._needsQuoting` helper was extended in iter-004 with
two additional rules so the form's emitted YAML round-trips faithfully:

- **Leading `-`** → quote (otherwise argv flags like `--port` or `-fsS`
  would parse as YAML sequence markers).
- **Leading digit** → quote (otherwise Docker healthcheck durations like
  `30s` or `5s` would parse as scalars-with-a-type-hint instead of strings).

Both additions are derived from the unit-test contract in
`yaml_form_builder_test.dart`; no public API surface changed.

### 11.2 — Raw-string literal in yaml_form_builder_test.dart

PRD §4 mandates that `${user_safe_id}` MUST be emitted LITERALLY in the
generated YAML. The Dart test that asserts this uses raw-string syntax
(`r'...'`) for the expected fixture; without `r` Dart would interpret
`${user_safe_id}` as string interpolation against an undefined identifier
and the file would fail `flutter analyze`. The library's runtime output
itself is built from non-interpolated `String` joins, so the LITERAL
guarantee from §4 is preserved.

### 11.3 — `routePath` constants added on four screens

Iter-005 added the five routes from §2.4 to `app.dart`. Four of the routed
screens (`admin_review_screen`, `admin_submission_detail_screen`,
`submission_detail_screen`, `submit_new_screen`) did not declare a
`routePath` constant. The PRD does not explicitly require them, but the
sibling `McpCatalogScreen` follows that convention and `context.pushNamed`
call-sites are cleaner with the constant. Added for consistency.

### 11.4 — Entry-point tile placement

§2.5 specifies the Community tile goes "at the top, ABOVE the Reload
catalog button". Iter-006 inserted `_CommunityTile` immediately above
`_ReloadBanner` in the loaded-state body of `mcp_catalog_screen.dart`,
matching the spec. Uses `Icons.public` (one of the two icons offered in
§2.5).

### 11.5 — Admin detection follows §2.6 probe-on-open pattern

No `GET /api/users/me/is-admin` endpoint exists server-side, so the
implementation uses the probe-on-open path from §2.6: a `403` on the
admin submissions endpoint hides the Admin tab; a `200` shows it. Result
cached per-session in a Riverpod `Provider<bool>` so navigation between
tabs does not re-probe.

### 11.6 — iOS build verification deferred (not a PRD regression)

The tracker requires `flutter build ios --no-codesign` to succeed. As of
iter-010 this command fails during `pod install` with:

```
[!] CocoaPods could not find compatible versions for pod "firebase_core":
    Specs satisfying the dependency were found, but they required a higher
    minimum deployment target.

Error: The plugin "firebase_core" requires a higher minimum iOS deployment
version than your application is targeting. To build, increase your
application's deployment target to at least 15.0.
```

This is a **pre-existing infra mismatch unrelated to this PRD**:

- `firebase_core ^4.9.0` was introduced in commit `3673511`
  (`feat(fcm): wire Android Firebase Cloud Messaging`) BEFORE this PRD
  started, and it requires iOS ≥15.0.
- `pockethands/ios/Runner.xcodeproj` sets `IPHONEOS_DEPLOYMENT_TARGET=13.0`
  in three build configurations and `pockethands/ios/Podfile` has its
  `platform :ios, '...'` line commented out (defaults to 13.0).
- The PRD work introduces **no iOS-native code** (it is pure Dart + tests +
  one `app.dart` GoRouter edit + one tile in `mcp_catalog_screen.dart`),
  so the chance this PRD specifically broke iOS Pods is negligible.
- A secondary environment finding: `/opt/homebrew/bin/pod` is broken on
  this Mac (bigdecimal gem cannot resolve under Homebrew Ruby 3.4.2). The
  working pod is `/Users/bigsms/.rvm/gems/ruby-2.6.6/bin/pod` (1.16.2);
  the invocation `PATH=/Users/bigsms/.rvm/gems/ruby-2.6.6/bin:$PATH
  flutter build ios --no-codesign` gets past the CocoaPods broken-install
  warning before hitting the deployment-target failure above.

**Recommended fix (out of scope for this PRD):** bump
`IPHONEOS_DEPLOYMENT_TARGET` to `15.0` (or `16.0`) in
`Runner.xcodeproj` (3 configs) and uncomment the platform line in
`Podfile`. That belongs to a separate iOS-infra ticket, not the community
catalog feature work.

The Android build (`flutter build apk --debug`) succeeded cleanly in
iter-008, which exercises the same pure-Dart code paths and is the best
available proxy for "no toolchain-level regression introduced by this
PRD" given the iOS infra block.

### 11.7 — Sentinel review

The whole-batch Sentinel review (iter-009, `thorough` mode, runId
`gsa7oa84lm6yfbfoe496i760`) returned verdict=pass with 0 findings against
the full 21-file PRD diff (100 KB / 2933 lines). No triage required.

---

## §12 — Open questions for Joseph (pre-answered defaults)

| Q | Default |
|---|---|
| Should we ship a YAML syntax highlighter for the preview? | NO — monospace plain is fine for v1. |
| Should we offer to import an existing catalog YAML to pre-fill the form? | NO — too much surface area for v1. |
| Should we support drafts (save form without submitting)? | NO — closing the screen drops state. Future PRD if users complain. |
| Should the admin tab badge show a count of pending submissions? | YES — small UX win, ~30 min of work. Probe count via `?status=pending` on screen open. |
| Should we push-notify (FCM) on approval/rejection? | NO — separate PRD. Users poll via My Submissions for v1. |
| Should the form support per-screen drafts (autosave)? | NO. |
| Should admins be able to edit a submission before approving? | NO — same constraint as the server PRD §12. Reject + ask user to resubmit. |
| Should we show the docker image's pull status (does the image exist?) inline as the user types? | NO — server validates on submit. Could add a "Check image" button later. |

---

## §13 — Why this PRD is separate from the server PRD

Per the design conversation (2026-05-25): Ralph reliably builds
Python server code; Ralph is less reliable when a single PRD spans
both Python + Flutter because the Flutter toolchain occasionally
flakes and the loop's failure-recovery isn't optimized for mid-build
toolchain failures. Splitting keeps the success rate high and lets
the human (Joseph) test the server side independently via curl
before committing to the UI work.

**End of PRD.**
