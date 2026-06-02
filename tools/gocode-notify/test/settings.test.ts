import { test } from "node:test";
import assert from "node:assert/strict";
import {
  setSetting,
  validKeys,
  deepMerge,
  mergeSettings,
  DEFAULT_NOTIFY_SETTINGS,
  KEY_SPECS,
  type NotifySettings,
} from "../src/settings.js";

test("setSetting: boolean key coerces and nests", () => {
  const r = setSetting("auto_push.enabled", "true");
  assert.ok(r.ok);
  assert.deepEqual(r.partial, { auto_push: { enabled: true } });

  const f = setSetting("auto_push.enabled", "false");
  assert.ok(f.ok);
  assert.deepEqual(f.partial, { auto_push: { enabled: false } });
});

test("setSetting: kinds.* nest under kinds", () => {
  const r = setSetting("kinds.error", "false");
  assert.ok(r.ok);
  assert.deepEqual(r.partial, { kinds: { error: false } });
});

test("setSetting: unknown key is rejected with the valid-key list", () => {
  const r = setSetting("auto_push.nonsense", "true");
  assert.ok(!r.ok);
  assert.match(r.error, /unknown setting key "auto_push.nonsense"/);
  // The error lists at least one real key so the user can self-correct.
  assert.match(r.error, /auto_push\.enabled/);
});

test("setSetting: bad boolean value is rejected", () => {
  const r = setSetting("auto_push.enabled", "yes");
  assert.ok(!r.ok);
  assert.match(r.error, /expects a boolean/);
});

test("setSetting: int_nonneg accepts 0, rejects negative and non-int", () => {
  const zero = setSetting("min_duration_seconds", "0");
  assert.ok(zero.ok);
  assert.deepEqual(zero.partial, { min_duration_seconds: 0 });

  const neg = setSetting("min_duration_seconds", "-5");
  assert.ok(!neg.ok);
  assert.match(neg.error, /≥ 0/);

  const nan = setSetting("min_duration_seconds", "abc");
  assert.ok(!nan.ok);
  assert.match(nan.error, /expects an integer/);
});

test("setSetting: int_pos rejects 0", () => {
  const r = setSetting("commit_message.max_diff_bytes", "0");
  assert.ok(!r.ok);
  assert.match(r.error, /> 0/);

  const ok = setSetting("commit_message.max_diff_bytes", "1024");
  assert.ok(ok.ok);
  assert.deepEqual(ok.partial, { commit_message: { max_diff_bytes: 1024 } });
});

test("setSetting: enum mode validated", () => {
  const ok = setSetting("commit_message.mode", "deterministic");
  assert.ok(ok.ok);
  assert.deepEqual(ok.partial, { commit_message: { mode: "deterministic" } });

  const bad = setSetting("commit_message.mode", "magic");
  assert.ok(!bad.ok);
  assert.match(bad.error, /must be one of: auto, ai, deterministic/);
});

test("setSetting: string_or_null maps 'null' to null", () => {
  const n = setSetting("auto_push.default_branch", "null");
  assert.ok(n.ok);
  assert.deepEqual(n.partial, { auto_push: { default_branch: null } });

  const s = setSetting("auto_push.default_branch", "dev");
  assert.ok(s.ok);
  assert.deepEqual(s.partial, { auto_push: { default_branch: "dev" } });
});

test("setSetting: time keys validate HH:MM", () => {
  const ok = setSetting("quiet_hours.start", "23:30");
  assert.ok(ok.ok);
  assert.deepEqual(ok.partial, { quiet_hours: { start: "23:30" } });

  const bad = setSetting("quiet_hours.start", "25:00");
  assert.ok(!bad.ok);
  assert.match(bad.error, /HH:MM/);
});

test("setSetting: repoOnly key requires --repo", () => {
  const without = setSetting("auto_push.branch", "dev");
  assert.ok(!without.ok);
  assert.match(without.error, /per-repo override.*--repo/);

  const withRepo = setSetting("auto_push.branch", "dev", { repo: true });
  assert.ok(withRepo.ok);
  assert.deepEqual(withRepo.partial, { auto_push: { branch: "dev" } });
});

test("setSetting: quiet_hours shorthand HH:MM-HH:MM expands", () => {
  const r = setSetting("quiet_hours", "23:00-07:00");
  assert.ok(r.ok);
  assert.deepEqual(r.partial, {
    quiet_hours: { enabled: true, start: "23:00", end: "07:00" },
  });

  const bad = setSetting("quiet_hours", "nope");
  assert.ok(!bad.ok);
  assert.match(bad.error, /HH:MM-HH:MM/);
});

test("validKeys: sorted, covers every KEY_SPEC entry", () => {
  const keys = validKeys();
  assert.deepEqual(keys, [...keys].sort());
  assert.equal(keys.length, Object.keys(KEY_SPECS).length);
  assert.ok(keys.includes("auto_push.enabled"));
});

test("deepMerge: nested objects merge, scalars/null replace", () => {
  const base = { a: { x: 1, y: 2 }, b: 3, c: "keep" };
  const merged = deepMerge(base, { a: { y: 20, z: 30 }, b: null });
  assert.deepEqual(merged, { a: { x: 1, y: 20, z: 30 }, b: null, c: "keep" });
  // base untouched
  assert.deepEqual(base, { a: { x: 1, y: 2 }, b: 3, c: "keep" });
});

test("mergeSettings: per-repo override layers over global", () => {
  const global: NotifySettings = {
    ...DEFAULT_NOTIFY_SETTINGS,
    auto_push: { enabled: false, default_branch: null, allow_protected: false },
  };
  const merged = mergeSettings(global, { auto_push: { enabled: true, branch: "dev" } });
  assert.equal(merged.auto_push?.enabled, true);
  assert.equal(merged.auto_push?.branch, "dev");
  // un-overridden global keys survive the merge
  assert.equal(merged.auto_push?.allow_protected, false);
});

test("mergeSettings: no override returns a copy of global", () => {
  const merged = mergeSettings(DEFAULT_NOTIFY_SETTINGS, null);
  assert.deepEqual(merged, DEFAULT_NOTIFY_SETTINGS);
  assert.notEqual(merged, DEFAULT_NOTIFY_SETTINGS);
});
