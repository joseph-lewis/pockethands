// Tests for `notify_copy` — the desktop banner's wording mirror. These pin the
// CLI's decorated title/body to the EXACT strings the server (`dispatcher.py` /
// `notify_routes.py`) and the Flutter client (`push_notification_service.dart`)
// produce, so the Mac banner reads WORD-FOR-WORD like the phone push (PRD §3).
// If any of these break, the three surfaces have drifted — fix the table, don't
// loosen the test.
import { test } from "node:test";
import assert from "node:assert/strict";
import {
  decorateTitle,
  decorateBody,
  sourceLabelFor,
  truncateNotificationName,
  DEFAULT_TITLES,
  DEFAULT_BODIES,
  NOTIFICATION_NAME_MAX_LEN,
} from "../src/notify_copy.js";

// ── sourceLabelFor — mirror of Flutter `sourceLabelFor` / server `_source_label`

test("sourceLabelFor maps known IDE/loop tokens to their brand label", () => {
  assert.equal(sourceLabelFor("cursor"), "Cursor");
  assert.equal(sourceLabelFor("claude"), "Claude");
  assert.equal(sourceLabelFor("claude_code"), "Claude");
  assert.equal(sourceLabelFor("opencode"), "OpenCode");
  assert.equal(sourceLabelFor("gocode"), "GoCode");
  assert.equal(sourceLabelFor("ralph"), "Ralph");
  assert.equal(sourceLabelFor("homer"), "Homer");
});

test("sourceLabelFor is case/whitespace-insensitive", () => {
  assert.equal(sourceLabelFor("  CURSOR "), "Cursor");
  assert.equal(sourceLabelFor("Claude_Code"), "Claude");
});

test("sourceLabelFor returns undefined for in-app origins (no brand prefix)", () => {
  assert.equal(sourceLabelFor("manual"), undefined);
  assert.equal(sourceLabelFor("app"), undefined);
  assert.equal(sourceLabelFor("cli"), undefined);
  assert.equal(sourceLabelFor(undefined), undefined);
  assert.equal(sourceLabelFor(""), undefined);
  assert.equal(sourceLabelFor("   "), undefined);
});

test("sourceLabelFor title-cases an unknown token (Lovable/Base44 path)", () => {
  assert.equal(sourceLabelFor("lovable"), "Lovable");
  assert.equal(sourceLabelFor("base44"), "Base44");
});

// ── truncateNotificationName — mirror of server/client truncation

test("truncateNotificationName trims, drops blanks, and caps with an ellipsis", () => {
  assert.equal(truncateNotificationName("  alerc8  "), "alerc8");
  assert.equal(truncateNotificationName(""), undefined);
  assert.equal(truncateNotificationName("   "), undefined);
  assert.equal(truncateNotificationName(undefined), undefined);
  const long = "x".repeat(NOTIFICATION_NAME_MAX_LEN + 10);
  const capped = truncateNotificationName(long)!;
  assert.equal(capped.length, NOTIFICATION_NAME_MAX_LEN);
  assert.ok(capped.endsWith("…"));
});

// ── DEFAULT_TITLES / DEFAULT_BODIES — pinned to the server strings

test("DEFAULT_TITLES match the server's _DEFAULT_TITLES + LOOP_KIND_COPY", () => {
  assert.equal(DEFAULT_TITLES.finished, "Agent finished");
  assert.equal(DEFAULT_TITLES.error, "Agent hit an error");
  assert.equal(DEFAULT_TITLES.awaiting_input, "Agent needs you");
  assert.equal(DEFAULT_TITLES.loop_completed, "Autopilot finished");
  assert.equal(DEFAULT_TITLES.loop_halted, "Autopilot halted — needs you");
});

test("DEFAULT_BODIES match the server's _DEFAULT_BODIES + LOOP_KIND_COPY", () => {
  assert.equal(DEFAULT_BODIES.finished, "Your coding run finished — tap to review.");
  assert.equal(
    DEFAULT_BODIES.error,
    "Your coding run hit an error — tap to see what happened.",
  );
  assert.equal(
    DEFAULT_BODIES.awaiting_input,
    "Your coding run is waiting on you — tap to respond.",
  );
  assert.equal(DEFAULT_BODIES.loop_completed, "Your Autopilot loop finished — tap to review.");
  assert.equal(
    DEFAULT_BODIES.loop_halted,
    "Your Autopilot loop stopped and needs your input — tap to resolve.",
  );
});

// ── decorateTitle — the headline assembly, mirroring _decorated_title exactly

test("decorateTitle: IDE finished push reads '✅ <Source> · <project> — <title>'", () => {
  assert.equal(
    decorateTitle({ kind: "finished", source: "cursor", project: "alerc8" }),
    "✅ Cursor · alerc8 — Agent finished",
  );
  assert.equal(
    decorateTitle({ kind: "error", source: "claude", project: "openhandapp" }),
    "❌ Claude · openhandapp — Agent hit an error",
  );
  assert.equal(
    decorateTitle({ kind: "awaiting_input", source: "cursor", project: "x" }),
    "❓ Cursor · x — Agent needs you",
  );
});

test("decorateTitle: no source label → emoji + project only", () => {
  assert.equal(
    decorateTitle({ kind: "finished", source: "manual", project: "alerc8" }),
    "✅ alerc8 — Agent finished",
  );
});

test("decorateTitle: no source AND no project → bare emoji + default title", () => {
  assert.equal(decorateTitle({ kind: "finished", source: "manual" }), "✅ Agent finished");
});

test("decorateTitle: autopilot/loop kinds carry 'Autopilot', suppress project", () => {
  // loop_completed has no source label and no project (suppressed) → the prefix
  // is just "Autopilot", matching the phone's loop ping headline.
  assert.equal(
    decorateTitle({ kind: "loop_completed", project: "alerc8" }),
    "✅ Autopilot — Autopilot finished",
  );
});

test("decorateTitle: an explicit title overrides the per-kind default", () => {
  assert.equal(
    decorateTitle({ kind: "finished", source: "cursor", project: "alerc8", title: "Refactor done" }),
    "✅ Cursor · alerc8 — Refactor done",
  );
});

test("decorateTitle: idempotent on a pre-prefixed emoji (no double emoji)", () => {
  assert.equal(
    decorateTitle({ kind: "finished", source: "cursor", project: "x", title: "✅ Already" }),
    "✅ Cursor · x — Already",
  );
});

test("decorateTitle: long project is truncated to the cap (matches phone)", () => {
  const long = "p".repeat(NOTIFICATION_NAME_MAX_LEN + 5);
  const out = decorateTitle({ kind: "finished", source: "cursor", project: long });
  assert.ok(out.includes("…"), "project segment is ellipsized like the phone");
});

// ── decorateBody — folds project (+ chat) into the body, mirroring _decorated_body

test("decorateBody: project + per-kind default body when no explicit body", () => {
  assert.equal(
    decorateBody({ kind: "finished", project: "alerc8" }),
    "alerc8 · Your coding run finished — tap to review.",
  );
});

test("decorateBody: project › chat · body when a chat title is present", () => {
  assert.equal(
    decorateBody({ kind: "finished", project: "alerc8", chat: "Fix auth" }),
    "alerc8 › Fix auth · Your coding run finished — tap to review.",
  );
});

test("decorateBody: explicit body overrides the per-kind default", () => {
  assert.equal(
    decorateBody({ kind: "finished", project: "alerc8", body: "Pushed to dev" }),
    "alerc8 · Pushed to dev",
  );
});

test("decorateBody: no project/chat → raw (or default) body unchanged", () => {
  assert.equal(decorateBody({ kind: "finished", body: "Pushed to dev" }), "Pushed to dev");
  assert.equal(
    decorateBody({ kind: "finished" }),
    "Your coding run finished — tap to review.",
  );
});
