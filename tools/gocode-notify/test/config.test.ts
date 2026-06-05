import { test } from "node:test";
import assert from "node:assert/strict";
import { promises as fs } from "node:fs";
import os from "node:os";
import path from "node:path";
import {
  writeCredentials,
  writeConfig,
  readConfig,
  type Credentials,
} from "../src/creds.js";
import {
  resolveNotifySettings,
  readSettingsCache,
  writeCacheEntry,
  isFresh,
  cacheKeyForScope,
  parseConfigArgs,
  cmdConfig,
  GLOBAL_CACHE_KEY,
  DEFAULT_CACHE_TTL_MS,
  type CacheEntry,
} from "../src/config.js";
import { DEFAULT_NOTIFY_SETTINGS, type NotifySettings } from "../src/settings.js";
import type { RepoIdentity } from "../src/repo_key.js";

/** Fresh temp HOME pointing PathOpts at it. */
async function tempHome(): Promise<{ home: string }> {
  const home = await fs.mkdtemp(path.join(os.tmpdir(), "gocode-config-"));
  return { home };
}

async function pair(home: { home: string }): Promise<void> {
  const creds: Credentials = {
    api_key: "gck_testkey0000000000000000000000",
    server: "https://server.example",
    user_id: "github:123",
    label: "Test — Cursor",
  };
  await writeCredentials(creds, home);
}

interface FetchCall {
  url: string;
  method: string;
  body?: string;
  headers: Record<string, string>;
}

/**
 * Build a stub `fetch` that records calls and returns a JSON body. `responder`
 * maps a call → { status, body } (default 200). Throw inside the responder to
 * simulate a network failure.
 */
function stubFetch(
  responder: (call: FetchCall) => { status?: number; body: unknown },
): { impl: typeof fetch; calls: FetchCall[] } {
  const calls: FetchCall[] = [];
  const impl = (async (url: string | URL | Request, init?: RequestInit) => {
    const headers: Record<string, string> = {};
    const h = init?.headers as Record<string, string> | undefined;
    if (h) for (const [k, v] of Object.entries(h)) headers[k.toLowerCase()] = String(v);
    const call: FetchCall = {
      url: String(url),
      method: init?.method ?? "GET",
      body: typeof init?.body === "string" ? init.body : undefined,
      headers,
    };
    calls.push(call);
    const { status = 200, body } = responder(call);
    return new Response(JSON.stringify(body), {
      status,
      headers: { "content-type": "application/json" },
    });
  }) as unknown as typeof fetch;
  return { impl, calls };
}

const fakeRepo: RepoIdentity = {
  repo_key: "abc123def4567890",
  repo_label: "octocat/hello",
  synced: true,
};

// ── cache primitives ──────────────────────────────────────────────────────────

test("writeCacheEntry + readSettingsCache round-trip, preserving other config keys", async () => {
  const home = await tempHome();
  // A pre-existing unrelated pref must survive a cache write (round-trips, §0.1).
  await writeConfig({ source: "cursor", server: "https://x" }, home);

  const entry: CacheEntry = {
    settings: { auto_push: { enabled: true } },
    fetched_at_ms: 1000,
    repo_label: "octocat/hello",
  };
  await writeCacheEntry(fakeRepo.repo_key, entry, home);

  const cache = await readSettingsCache(home);
  assert.deepEqual(cache.entries[fakeRepo.repo_key], entry);

  const cfg = await readConfig(home);
  assert.equal(cfg?.source, "cursor");
  assert.equal(cfg?.server, "https://x");
});

test("readSettingsCache returns empty for a missing/corrupt config", async () => {
  const home = await tempHome();
  const cache = await readSettingsCache(home);
  assert.deepEqual(cache.entries, {});
});

test("isFresh respects the TTL window", () => {
  const entry: CacheEntry = { settings: {}, fetched_at_ms: 1_000 };
  assert.equal(isFresh(entry, 60_000, 1_000 + 59_000), true);
  assert.equal(isFresh(entry, 60_000, 1_000 + 60_001), false);
});

test("cacheKeyForScope maps global vs repo", () => {
  assert.equal(cacheKeyForScope({ kind: "global" }), GLOBAL_CACHE_KEY);
  assert.equal(cacheKeyForScope({ kind: "repo", repo: fakeRepo }), fakeRepo.repo_key);
});

// ── resolveNotifySettings (hot path) ───────────────────────────────────────────

test("resolveNotifySettings: fresh cache hit skips the network", async () => {
  const home = await tempHome();
  await pair(home);
  const now = 10_000;
  await writeCacheEntry(
    GLOBAL_CACHE_KEY,
    { settings: { auto_push: { enabled: true } }, fetched_at_ms: now - 1_000 },
    home,
  );
  const { impl, calls } = stubFetch(() => ({ body: {} }));

  const res = await resolveNotifySettings({
    home: home.home,
    fetchImpl: impl,
    now: () => now,
  });
  assert.equal(res.source, "cache");
  assert.equal(res.settings.auto_push?.enabled, true);
  assert.equal(calls.length, 0, "fresh cache must not hit the network");
});

test("resolveNotifySettings: stale cache triggers a network pull and re-caches", async () => {
  const home = await tempHome();
  await pair(home);
  const now = 1_000_000;
  await writeCacheEntry(
    GLOBAL_CACHE_KEY,
    { settings: { auto_push: { enabled: false } }, fetched_at_ms: now - DEFAULT_CACHE_TTL_MS - 1 },
    home,
  );
  const serverBlob: NotifySettings = { auto_push: { enabled: true, default_branch: "dev" } };
  const { impl, calls } = stubFetch(() => ({ body: serverBlob }));

  const res = await resolveNotifySettings({
    home: home.home,
    fetchImpl: impl,
    now: () => now,
  });
  assert.equal(res.source, "network");
  assert.equal(res.settings.auto_push?.default_branch, "dev");
  assert.equal(calls.length, 1);
  assert.equal(calls[0].method, "GET");
  assert.match(calls[0].headers["authorization"], /^Bearer gck_/);

  // The fresh value is now cached with the current timestamp.
  const cache = await readSettingsCache(home);
  assert.equal(cache.entries[GLOBAL_CACHE_KEY].fetched_at_ms, now);
  assert.equal(cache.entries[GLOBAL_CACHE_KEY].settings.auto_push?.default_branch, "dev");
});

test("resolveNotifySettings: network failure falls back to stale cache", async () => {
  const home = await tempHome();
  await pair(home);
  const now = 1_000_000;
  await writeCacheEntry(
    GLOBAL_CACHE_KEY,
    { settings: { auto_push: { enabled: true } }, fetched_at_ms: now - DEFAULT_CACHE_TTL_MS - 1 },
    home,
  );
  const impl = (async () => {
    throw new Error("ECONNREFUSED");
  }) as unknown as typeof fetch;

  const res = await resolveNotifySettings({ home: home.home, fetchImpl: impl, now: () => now });
  assert.equal(res.source, "cache");
  assert.equal(res.settings.auto_push?.enabled, true);
});

test("resolveNotifySettings: no cache + unpaired → conservative defaults (auto-push OFF)", async () => {
  const home = await tempHome();
  const { impl, calls } = stubFetch(() => ({ body: {} }));
  const res = await resolveNotifySettings({ home: home.home, fetchImpl: impl });
  assert.equal(res.source, "default");
  assert.equal(res.settings.auto_push?.enabled, false);
  assert.equal(calls.length, 0, "unpaired must not attempt the network");
  assert.deepEqual(res.settings, DEFAULT_NOTIFY_SETTINGS);
});

test("resolveNotifySettings: forcePull ignores a fresh cache", async () => {
  const home = await tempHome();
  await pair(home);
  const now = 10_000;
  await writeCacheEntry(
    GLOBAL_CACHE_KEY,
    { settings: { auto_push: { enabled: false } }, fetched_at_ms: now },
    home,
  );
  const { impl, calls } = stubFetch(() => ({ body: { auto_push: { enabled: true } } }));
  const res = await resolveNotifySettings({
    home: home.home,
    fetchImpl: impl,
    now: () => now,
    forcePull: true,
  });
  assert.equal(res.source, "network");
  assert.equal(res.settings.auto_push?.enabled, true);
  assert.equal(calls.length, 1);
});

test("resolveNotifySettings: repo scope sends repo_key + caches under it", async () => {
  const home = await tempHome();
  await pair(home);
  const now = 5_000;
  const { impl, calls } = stubFetch(() => ({ body: { auto_push: { enabled: true, branch: "dev" } } }));
  const res = await resolveNotifySettings({
    home: home.home,
    fetchImpl: impl,
    now: () => now,
    repo: fakeRepo,
  });
  assert.equal(res.source, "network");
  assert.match(calls[0].url, /repo_key=abc123def4567890/);
  const cache = await readSettingsCache(home);
  assert.ok(cache.entries[fakeRepo.repo_key]);
  assert.equal(cache.entries[fakeRepo.repo_key].repo_label, "octocat/hello");
});

// ── parseConfigArgs ─────────────────────────────────────────────────────────

test("parseConfigArgs: positionals + flags", () => {
  const p = parseConfigArgs(["set", "auto_push.enabled", "true", "--repo"]);
  assert.equal(p.sub, "set");
  assert.deepEqual(p.positionals, ["auto_push.enabled", "true"]);
  assert.equal(p.repo, true);

  const g = parseConfigArgs(["get", "--server", "https://s", "--json"]);
  assert.equal(g.sub, "get");
  assert.equal(g.server, "https://s");
  assert.equal(g.json, true);
  assert.deepEqual(g.positionals, []);

  const eq = parseConfigArgs(["get", "--server=https://e"]);
  assert.equal(eq.server, "https://e");
});

// ── cmdConfig ─────────────────────────────────────────────────────────────────

function sink(): { fn: (l: string) => void; lines: string[] } {
  const lines: string[] = [];
  return { fn: (l: string) => lines.push(l), lines };
}

test("cmdConfig get: prints merged settings from server", async () => {
  const home = await tempHome();
  await pair(home);
  const out = sink();
  const err = sink();
  const { impl, calls } = stubFetch(() => ({ body: { auto_push: { enabled: true } } }));
  const code = await cmdConfig(["get"], {
    home: home.home,
    fetchImpl: impl,
    out: out.fn,
    err: err.fn,
    now: () => 1,
    ttlMs: DEFAULT_CACHE_TTL_MS,
  });
  assert.equal(code, 0);
  assert.equal(calls.length, 1);
  const printed = JSON.parse(out.lines.join("\n"));
  assert.equal(printed.auto_push.enabled, true);
});

test("cmdConfig set: validates, PUTs the nested partial, refreshes cache", async () => {
  const home = await tempHome();
  await pair(home);
  const out = sink();
  const err = sink();
  const merged: NotifySettings = { auto_push: { enabled: true } };
  const { impl, calls } = stubFetch(() => ({ body: merged }));

  const code = await cmdConfig(["set", "auto_push.enabled", "true"], {
    home: home.home,
    fetchImpl: impl,
    out: out.fn,
    err: err.fn,
    now: () => 42,
  });
  assert.equal(code, 0);
  assert.equal(calls.length, 1);
  assert.equal(calls[0].method, "PUT");
  assert.match(calls[0].url, /\/api\/v1\/notify\/settings$/);
  assert.deepEqual(JSON.parse(calls[0].body ?? "{}"), { auto_push: { enabled: true } });

  const cache = await readSettingsCache(home);
  assert.equal(cache.entries[GLOBAL_CACHE_KEY].settings.auto_push?.enabled, true);
  assert.equal(cache.entries[GLOBAL_CACHE_KEY].fetched_at_ms, 42);
});

// ── notify-threshold cross-surface parity (PRD T-P6) ──────────────────────────
// `min_duration_seconds` is the ONE setting both the app (notify_settings_screen
// `_pickMinDuration`) and this CLI can change. These two tests pin the exact key
// end-to-end on the CLI surface so it can never silently drift away from the
// Flutter `notify_settings_service.dart` endpoint/shape: write hits the SAME
// `/api/v1/notify/settings` PUT the app uses, read surfaces whatever the server
// (single source of truth) returns — i.e. a change made on the OTHER surface.

test("cmdConfig set min_duration_seconds: PUTs the notify threshold to the app's endpoint", async () => {
  const home = await tempHome();
  await pair(home);
  const out = sink();
  const err = sink();
  // Server (source of truth) echoes the new threshold back as the merged blob.
  const merged: NotifySettings = { min_duration_seconds: 120 };
  const { impl, calls } = stubFetch(() => ({ body: merged }));

  const code = await cmdConfig(["set", "min_duration_seconds", "120"], {
    home: home.home,
    fetchImpl: impl,
    out: out.fn,
    err: err.fn,
    now: () => 7,
  });
  assert.equal(code, 0);
  assert.equal(calls.length, 1);
  // Same verb + endpoint the Flutter app's NotifySettingsService.patchGlobal uses.
  assert.equal(calls[0].method, "PUT");
  assert.match(calls[0].url, /\/api\/v1\/notify\/settings$/);
  // Minimal leaf diff — does not clobber the rest of the user's blob.
  assert.deepEqual(JSON.parse(calls[0].body ?? "{}"), { min_duration_seconds: 120 });

  const cache = await readSettingsCache(home);
  assert.equal(
    cache.entries[GLOBAL_CACHE_KEY].settings.min_duration_seconds,
    120,
  );
});

test("cmdConfig get: reflects a min_duration_seconds changed on the other surface", async () => {
  const home = await tempHome();
  await pair(home);
  const out = sink();
  const err = sink();
  // Simulate the threshold having been changed in the APP: the server now
  // returns the new value; a fresh `config get` must surface it (propagation).
  const { impl, calls } = stubFetch(() => ({ body: { min_duration_seconds: 300 } }));
  const code = await cmdConfig(["get"], {
    home: home.home,
    fetchImpl: impl,
    out: out.fn,
    err: err.fn,
    now: () => 1,
    ttlMs: DEFAULT_CACHE_TTL_MS,
  });
  assert.equal(code, 0);
  assert.equal(calls.length, 1);
  const printed = JSON.parse(out.lines.join("\n"));
  assert.equal(printed.min_duration_seconds, 300);
});

test("cmdConfig set: unknown key fails (exit 2) without touching the network", async () => {
  const home = await tempHome();
  await pair(home);
  const err = sink();
  const { impl, calls } = stubFetch(() => ({ body: {} }));
  const code = await cmdConfig(["set", "bogus.key", "1"], {
    home: home.home,
    fetchImpl: impl,
    err: err.fn,
  });
  assert.equal(code, 2);
  assert.equal(calls.length, 0);
  assert.match(err.lines.join("\n"), /unknown setting key/);
});

test("cmdConfig set: missing value is a usage error (exit 2)", async () => {
  const home = await tempHome();
  await pair(home);
  const err = sink();
  const code = await cmdConfig(["set", "auto_push.enabled"], { home: home.home, err: err.fn });
  assert.equal(code, 2);
  assert.match(err.lines.join("\n"), /usage: config set/);
});

test("cmdConfig set: not paired fails (exit 1)", async () => {
  const home = await tempHome(); // no credentials
  const err = sink();
  const { impl, calls } = stubFetch(() => ({ body: {} }));
  const code = await cmdConfig(["set", "auto_push.enabled", "true"], {
    home: home.home,
    fetchImpl: impl,
    err: err.fn,
  });
  assert.equal(code, 1);
  assert.equal(calls.length, 0);
  assert.match(err.lines.join("\n"), /not paired/);
});

test("cmdConfig set --repo: writes to the per-repo override endpoint", async () => {
  const home = await tempHome();
  await pair(home);
  const out = sink();
  const err = sink();
  const { impl, calls } = stubFetch(() => ({ body: { auto_push: { branch: "dev" } } }));
  const code = await cmdConfig(["set", "auto_push.branch", "dev", "--repo"], {
    home: home.home,
    fetchImpl: impl,
    out: out.fn,
    err: err.fn,
    deriveRepo: async () => fakeRepo,
    now: () => 7,
  });
  assert.equal(code, 0);
  assert.equal(calls[0].method, "PUT");
  assert.match(calls[0].url, /\/api\/v1\/notify\/settings\/projects\/abc123def4567890/);
  const cache = await readSettingsCache(home);
  assert.ok(cache.entries[fakeRepo.repo_key]);
});

test("cmdConfig pull: network ok exits 0; network down exits 1", async () => {
  const home = await tempHome();
  await pair(home);
  const out = sink();
  const err = sink();
  const okFetch = stubFetch(() => ({ body: { auto_push: { enabled: true } } }));
  const okCode = await cmdConfig(["pull"], {
    home: home.home,
    fetchImpl: okFetch.impl,
    out: out.fn,
    err: err.fn,
    now: () => 1,
  });
  assert.equal(okCode, 0);
  assert.match(out.lines.join("\n"), /Pulled latest settings/);

  const down = (async () => {
    throw new Error("offline");
  }) as unknown as typeof fetch;
  const home2 = await tempHome();
  await pair(home2);
  const err2 = sink();
  const downCode = await cmdConfig(["pull"], {
    home: home2.home,
    fetchImpl: down,
    err: err2.fn,
    now: () => 1,
  });
  assert.equal(downCode, 1);
  assert.match(err2.lines.join("\n"), /server unreachable/);
});

test("cmdConfig: missing/unknown subcommand is a usage error (exit 2)", async () => {
  const err = sink();
  const code = await cmdConfig([], { err: err.fn });
  assert.equal(code, 2);
  assert.match(err.lines.join("\n"), /expected a subcommand/);
});
