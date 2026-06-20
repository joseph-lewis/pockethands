// Tests for `fireSendDesktop` — the branded desktop banner that `cmdSend` fires
// IN PARALLEL with the phone push for EVERY kind (notably `awaiting_input`
// questions and `error`s that never flow through the `on-stop` finish
// dispatcher). This is the parity twin of `on_stop.fireDesktop`.
//
// These tests inject a `notifyDesktopImpl` stub so NO real OS banner is raised,
// and seed a cached `notify_settings` blob so the settings resolve is a cache
// hit (no network). We deliberately do NOT set GOCODE_NOTIFY_NO_DESKTOP here
// (that would short-circuit the whole path) — the injected impl is what keeps
// the banner virtual.
import { test } from "node:test";
import assert from "node:assert/strict";
import { promises as fs } from "node:fs";
import os from "node:os";
import path from "node:path";
import { fireSendDesktop } from "../src/cli.js";
import { deriveRepoIdentity } from "../src/repo_key.js";
import type { SendPayload } from "../src/send.js";
import type {
  DesktopPayload,
  DesktopResult,
  NotifyDesktopOptions,
} from "../src/desktop_notify.js";

/** Fresh temp HOME. */
async function tempHome(): Promise<string> {
  return fs.mkdtemp(path.join(os.tmpdir(), "gocode-send-desktop-"));
}

/**
 * Seed `~/.gocode/config.json` with a cached notify_settings entry for the
 * `local:<cwd-basename>` repo key (cmdSend runs in process.cwd(), which in the
 * test runner has no git origin → local fallback) so `resolveNotifySettings`
 * returns a CACHE HIT (no network) with the given `desktop` block.
 */
async function seedSettings(
  home: string,
  desktop: { enabled?: boolean; sound?: boolean } | undefined,
): Promise<void> {
  const dir = path.join(home, ".gocode");
  await fs.mkdir(dir, { recursive: true });
  // `fireSendDesktop` derives the repo from process.cwd(), which in this repo
  // resolves to the git-origin (synced) key — NOT a `local:` fallback. Seed the
  // cache under the SAME key the resolver will look up, so this is a robust
  // cache hit regardless of whether the test cwd has an origin.
  const repo = await deriveRepoIdentity(process.cwd());
  const base = repo.repo_key;
  const settings: Record<string, unknown> = {
    version: 1,
    kinds: {
      finished: true,
      error: true,
      awaiting_input: true,
      loop_completed: true,
      loop_halted: true,
      git_conflict: true,
    },
  };
  if (desktop) settings.desktop = desktop;
  const blob = {
    notify_settings: {
      entries: {
        // CacheEntry.settings is the MERGED NotifySettings blob DIRECTLY (not the
        // server's {settings, updated_at, updated_by} wire wrapper).
        [base]: {
          settings,
          // Recent fetched_at so the entry is a FRESH cache hit (TTL is 60s by
          // default), avoiding any network resolve in the test.
          fetched_at_ms: Date.now(),
          repo_label: repo.repo_label,
        },
      },
    },
  };
  await fs.writeFile(path.join(dir, "config.json"), JSON.stringify(blob), "utf8");
}

/** A notifyDesktop stub that records the banners it was asked to show. */
function recordingDesktop(): {
  impl: (p: DesktopPayload, o?: NotifyDesktopOptions) => Promise<DesktopResult>;
  calls: DesktopPayload[];
} {
  const calls: DesktopPayload[] = [];
  const impl = async (p: DesktopPayload): Promise<DesktopResult> => {
    calls.push(p);
    return { ok: true, platform: "darwin" };
  };
  return { impl, calls };
}

test("fireSendDesktop pops a banner for an awaiting_input (question) send", async () => {
  const home = await tempHome();
  await seedSettings(home, { enabled: true, sound: true });
  const rec = recordingDesktop();

  const payload: SendPayload = { kind: "awaiting_input", source: "cursor" };
  const res = await fireSendDesktop(payload, { home, notifyDesktopImpl: rec.impl });

  assert.equal(rec.calls.length, 1, "exactly one desktop banner for a question send");
  assert.ok(res?.ok, "result reflects the stub's ok:true");
  const banner = rec.calls[0];
  // Decorated per-kind default copy (the question emoji + default body), since
  // no explicit --title/--body was supplied.
  assert.match(banner.title ?? "", /❓/, "question banner carries the ❓ emoji");
  assert.match(banner.body ?? "", /waiting on you/i, "question banner uses the awaiting_input body");
  assert.equal(banner.kind, "awaiting_input");
  assert.equal(banner.sound, true, "sound honoured from settings");
});

test("fireSendDesktop is a no-op when desktop.enabled === false", async () => {
  const home = await tempHome();
  await seedSettings(home, { enabled: false, sound: true });
  const rec = recordingDesktop();

  const payload: SendPayload = { kind: "awaiting_input", source: "cursor" };
  const res = await fireSendDesktop(payload, { home, notifyDesktopImpl: rec.impl });

  assert.equal(rec.calls.length, 0, "no banner when desktop is disabled");
  assert.equal(res, undefined);
});

test("fireSendDesktop honours desktop.sound === false (banner, no sound)", async () => {
  const home = await tempHome();
  await seedSettings(home, { enabled: true, sound: false });
  const rec = recordingDesktop();

  await fireSendDesktop({ kind: "error", source: "cursor" }, { home, notifyDesktopImpl: rec.impl });

  assert.equal(rec.calls.length, 1);
  assert.equal(rec.calls[0].sound, false, "sound suppressed when desktop.sound is false");
});

test("fireSendDesktop lets an explicit --title/--body override the default copy", async () => {
  const home = await tempHome();
  await seedSettings(home, { enabled: true, sound: true });
  const rec = recordingDesktop();

  await fireSendDesktop(
    { kind: "awaiting_input", source: "cursor", title: "Custom T", body: "Custom B" },
    { home, notifyDesktopImpl: rec.impl },
  );

  assert.equal(rec.calls.length, 1);
  assert.equal(rec.calls[0].title, "Custom T", "explicit title wins");
  assert.equal(rec.calls[0].body, "Custom B", "explicit body wins");
});

test("fireSendDesktop never throws when the desktop impl rejects", async () => {
  const home = await tempHome();
  await seedSettings(home, { enabled: true, sound: true });
  const throwing = async (): Promise<DesktopResult> => {
    throw new Error("boom");
  };

  // Must resolve to undefined, not reject — a banner can never break a send.
  const res = await fireSendDesktop(
    { kind: "finished", source: "cursor" },
    { home, notifyDesktopImpl: throwing },
  );
  assert.equal(res, undefined);
});

test("fireSendDesktop is a no-op under GOCODE_NOTIFY_NO_DESKTOP (no settings fetch)", async () => {
  const home = await tempHome();
  // No seeded settings on purpose: if the env guard works we bail BEFORE any
  // settings resolve, so the absence of a cache must not matter.
  const rec = recordingDesktop();
  const prev = process.env.GOCODE_NOTIFY_NO_DESKTOP;
  process.env.GOCODE_NOTIFY_NO_DESKTOP = "1";
  try {
    const res = await fireSendDesktop(
      { kind: "awaiting_input", source: "cursor" },
      { home, notifyDesktopImpl: rec.impl },
    );
    assert.equal(rec.calls.length, 0, "env opt-out skips the banner entirely");
    assert.equal(res, undefined);
  } finally {
    if (prev === undefined) delete process.env.GOCODE_NOTIFY_NO_DESKTOP;
    else process.env.GOCODE_NOTIFY_NO_DESKTOP = prev;
  }
});
