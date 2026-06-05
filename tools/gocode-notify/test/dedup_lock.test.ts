// Tests for the client-side cross-source notify dedup fast-path (T-N2 / PRD §2.2).
//
// Two halves:
//   1. checkDedupLock() — the lock primitive, exercised with an in-memory fs and
//      an injected clock. Covers the T-N2 verify matrix exactly:
//        • two sources in the SAME bucket → the second no-ops (suppress)
//        • a DIFFERENT bucket → both send
//        • a STALE lock (> window) → both send
//        • a lock I/O error → falls back to sending (fail-open)
//      plus the identity guards (same-source, missing repo, disabled window).
//   2. onStop() integration — the dispatcher consults the lock on the plain-send
//      path only, suppresses on "suppress", fails open on a throw, and NEVER
//      consults it on the auto-push or dry-run paths.
import { test } from "node:test";
import assert from "node:assert/strict";
import {
  checkDedupLock,
  envDedupWindowMs,
  dedupLockPath,
  BUCKET_MS,
  DEFAULT_DEDUP_WINDOW_MS,
  type DedupFs,
  type DedupLockOptions,
} from "../src/dedup_lock.js";
import { onStop } from "../src/on_stop.js";
import type { PushOnStopOptions, PushResult } from "../src/push.js";
import type { SendPayload, SendResult } from "../src/send.js";
import type { ResolveResult } from "../src/config.js";
import type { RepoIdentity } from "../src/repo_key.js";
import type { NotifySettings } from "../src/settings.js";

const REPO: RepoIdentity = { repo_key: "abc123def456abcd", repo_label: "owner/repo", synced: true };

/** A resolveSettings stub returning the given blob with a fixed source. */
function stubResolve(settings: NotifySettings, source: ResolveResult["source"] = "cache") {
  return async (): Promise<ResolveResult> => ({ settings, source });
}

/** Settings with auto-push enabled / disabled. */
function settings(autoPushEnabled: boolean): NotifySettings {
  return { auto_push: { enabled: autoPushEnabled }, commit_message: { mode: "auto" } };
}

/** An in-memory {@link DedupFs} so the lock primitive needs no real disk. */
function memFs(): DedupFs & { store: Map<string, string> } {
  const store = new Map<string, string>();
  return {
    store,
    async readFile(file: string): Promise<string> {
      const v = store.get(file);
      if (v === undefined) {
        const err = new Error(`ENOENT: ${file}`) as NodeJS.ErrnoException;
        err.code = "ENOENT";
        throw err;
      }
      return v;
    },
    async writeFile(file: string, data: string): Promise<void> {
      store.set(file, data);
    },
    async mkdir(): Promise<undefined> {
      return undefined;
    },
  };
}

/** A fs whose every op throws a non-ENOENT error — the I/O-error fault case. */
const brokenFs: DedupFs = {
  async readFile(): Promise<string> {
    throw new Error("EIO: read blew up");
  },
  async writeFile(): Promise<void> {
    throw new Error("EIO: write blew up");
  },
  async mkdir(): Promise<undefined> {
    throw new Error("EIO: mkdir blew up");
  },
};

// A timestamp safely inside one minute bucket (1000ms past a bucket boundary).
const T = BUCKET_MS * 100 + 1_000;

function opts(over: Partial<DedupLockOptions> = {}): DedupLockOptions {
  return {
    repoKey: REPO.repo_key,
    kind: "finished",
    source: "cursor",
    windowMs: 8_000,
    now: () => T,
    fsImpl: memFs(),
    ...over,
  };
}

// ── 1. the lock primitive ──────────────────────────────────────────────────────

test("two sources in the SAME bucket → first sends, second is suppressed", async () => {
  const fs = memFs();
  const first = await checkDedupLock(opts({ source: "cursor", fsImpl: fs, now: () => T }));
  const second = await checkDedupLock(opts({ source: "claude_code", fsImpl: fs, now: () => T }));
  assert.equal(first, "send", "first arrival (cursor) sends and claims the bucket");
  assert.equal(second, "suppress", "second arrival (claude) sees the fresh cross-source lock → no-op");
  assert.equal(fs.store.size, 1, "exactly one lock file for the bucket");
});

test("a DIFFERENT minute-bucket → both sources send", async () => {
  const fs = memFs();
  const tA = BUCKET_MS * 100 + 59_000; // late in bucket 100
  const tB = BUCKET_MS * 101 + 1_000; // early in bucket 101 (2s later, different bucket)
  const a = await checkDedupLock(opts({ source: "cursor", fsImpl: fs, now: () => tA }));
  const b = await checkDedupLock(opts({ source: "claude_code", fsImpl: fs, now: () => tB }));
  assert.equal(a, "send");
  assert.equal(b, "send", "different bucket file → no cross-source lock to see");
  assert.equal(fs.store.size, 2, "one lock per bucket");
});

test("a STALE lock (> window) in the same bucket → both send", async () => {
  const fs = memFs();
  const first = await checkDedupLock(opts({ source: "cursor", fsImpl: fs, now: () => T }));
  // 10s later — same minute bucket, but past the 8s window.
  const second = await checkDedupLock(opts({ source: "claude_code", fsImpl: fs, now: () => T + 10_000 }));
  assert.equal(first, "send");
  assert.equal(second, "send", "the prior lock is stale (>window) → not a duplicate, send + reclaim");
});

test("a lock I/O error → falls back to sending (fail-open)", async () => {
  const decision = await checkDedupLock(opts({ fsImpl: brokenFs }));
  assert.equal(decision, "send", "any fs error must never suppress — the server still dedups");
});

test("same source re-firing in the same bucket → send (identity guard, not a cross-source pair)", async () => {
  const fs = memFs();
  const first = await checkDedupLock(opts({ source: "cursor", fsImpl: fs, now: () => T }));
  const again = await checkDedupLock(opts({ source: "cursor", fsImpl: fs, now: () => T + 1_000 }));
  assert.equal(first, "send");
  assert.equal(again, "send", "only a DIFFERENT source suppresses — same source is left alone");
});

test("missing repo identity → send (cannot identity-scope, fail-open)", async () => {
  const fs = memFs();
  const decision = await checkDedupLock(opts({ repoKey: undefined, fsImpl: fs }));
  assert.equal(decision, "send");
  assert.equal(fs.store.size, 0, "no lock written when there is no repo identity");
});

test("a window of <= 0 disables the fast-path entirely → always send", async () => {
  const fs = memFs();
  await checkDedupLock(opts({ source: "cursor", windowMs: 0, fsImpl: fs }));
  const second = await checkDedupLock(opts({ source: "claude_code", windowMs: 0, fsImpl: fs }));
  assert.equal(second, "send", "disabled window never suppresses");
});

test("a different kind in the same bucket is a DISTINCT run → both send", async () => {
  const fs = memFs();
  const fin = await checkDedupLock(opts({ kind: "finished", source: "cursor", fsImpl: fs, now: () => T }));
  const err = await checkDedupLock(opts({ kind: "error", source: "claude_code", fsImpl: fs, now: () => T }));
  assert.equal(fin, "send");
  assert.equal(err, "send", "kind is part of the identity → different kinds never collapse");
});

test("dedupLockPath is deterministic per (repo, kind, bucket) and varies the file by bucket", () => {
  const p1 = dedupLockPath(REPO.repo_key, "finished", 100, { home: "/tmp/h" });
  const p1again = dedupLockPath(REPO.repo_key, "finished", 100, { home: "/tmp/h" });
  const p2 = dedupLockPath(REPO.repo_key, "finished", 101, { home: "/tmp/h" });
  assert.equal(p1, p1again, "stable for the same key");
  assert.notEqual(p1, p2, "a different bucket → a different lock file");
  assert.match(p1, /\/\.gocode\/dedup\/[0-9a-f]{16}\.lock$/, "lives under ~/.gocode/dedup as a hashed .lock");
});

// ── envDedupWindowMs ────────────────────────────────────────────────────────────

test("envDedupWindowMs reads GOCODE_NOTIFY_DEDUP_WINDOW_S (seconds → ms), else defaults", () => {
  assert.equal(envDedupWindowMs({} as NodeJS.ProcessEnv), DEFAULT_DEDUP_WINDOW_MS);
  assert.equal(envDedupWindowMs({ GOCODE_NOTIFY_DEDUP_WINDOW_S: "12" } as unknown as NodeJS.ProcessEnv), 12_000);
  assert.equal(envDedupWindowMs({ GOCODE_NOTIFY_DEDUP_WINDOW_S: "0" } as unknown as NodeJS.ProcessEnv), 0);
  assert.equal(
    envDedupWindowMs({ GOCODE_NOTIFY_DEDUP_WINDOW_S: "nonsense" } as unknown as NodeJS.ProcessEnv),
    DEFAULT_DEDUP_WINDOW_MS,
    "garbage falls back to the default",
  );
});

// ── 2. onStop integration (plain-send path only) ────────────────────────────────

test("onStop: a 'suppress' decision skips the send (mode=deduped, send never fires)", async () => {
  const sendCalls: SendPayload[] = [];
  const dedupArgs: DedupLockOptions[] = [];
  const res = await onStop({
    source: "claude_code",
    dedupeKey: "sess-stop",
    resolveSettings: stubResolve(settings(false)),
    deriveRepo: async () => REPO,
    dedupCheck: async (o) => {
      dedupArgs.push(o);
      return "suppress";
    },
    sendImpl: async (p) => {
      sendCalls.push(p);
      return { ok: true };
    },
  });
  assert.equal(res.mode, "deduped");
  assert.equal(sendCalls.length, 0, "the duplicate is suppressed locally — no send");
  // The dispatcher scopes the lock by repo_key + the finished kind + this source.
  assert.equal(dedupArgs.length, 1);
  assert.equal(dedupArgs[0].repoKey, REPO.repo_key);
  assert.equal(dedupArgs[0].kind, "finished");
  assert.equal(dedupArgs[0].source, "claude_code");
});

test("onStop: a 'send' decision lets exactly one finished ping through", async () => {
  const sendCalls: SendPayload[] = [];
  const res = await onStop({
    source: "cursor",
    resolveSettings: stubResolve(settings(false)),
    deriveRepo: async () => REPO,
    dedupCheck: async () => "send",
    sendImpl: async (p) => {
      sendCalls.push(p);
      return { ok: true };
    },
  });
  assert.equal(res.mode, "send");
  assert.equal(sendCalls.length, 1);
});

test("onStop: a throwing dedupCheck fails open → the send still fires", async () => {
  const sendCalls: SendPayload[] = [];
  const res = await onStop({
    source: "cursor",
    resolveSettings: stubResolve(settings(false)),
    deriveRepo: async () => REPO,
    dedupCheck: async () => {
      throw new Error("dedup blew up");
    },
    sendImpl: async (p) => {
      sendCalls.push(p);
      return { ok: true };
    },
  });
  assert.equal(res.mode, "send", "dedup must never block the send (defence in depth)");
  assert.equal(sendCalls.length, 1);
});

test("onStop: the auto-push path NEVER consults the dedup lock (git work must run)", async () => {
  const pushCalls: PushOnStopOptions[] = [];
  let dedupConsulted = false;
  const res = await onStop({
    source: "cursor",
    resolveSettings: stubResolve(settings(true)),
    deriveRepo: async () => REPO,
    dedupCheck: async () => {
      dedupConsulted = true;
      return "suppress";
    },
    pushImpl: async (o: PushOnStopOptions): Promise<PushResult> => {
      pushCalls.push(o);
      return { outcome: "pushed", notified: true };
    },
    sendImpl: async (): Promise<SendResult> => ({ ok: true }),
  });
  assert.equal(res.mode, "push");
  assert.equal(pushCalls.length, 1, "auto-push still runs the git flow");
  assert.equal(dedupConsulted, false, "the lock is scoped to the plain-send path, not auto-push");
});

test("onStop: --dry-run never consults the lock and sends nothing", async () => {
  let dedupConsulted = false;
  const res = await onStop({
    source: "cursor",
    dryRun: true,
    resolveSettings: stubResolve(settings(false)),
    deriveRepo: async () => REPO,
    dedupCheck: async () => {
      dedupConsulted = true;
      return "send";
    },
    sendImpl: async () => ({ ok: true }),
  });
  assert.equal(res.mode, "dry-run-send");
  assert.equal(dedupConsulted, false, "a dry-run writes no lock and consults none");
});
