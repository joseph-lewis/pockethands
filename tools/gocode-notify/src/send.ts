// Internal send() — the single code path every trigger (hook / loop / MCP / CLI)
// funnels through to POST `/api/v1/notify/send` (PRD §3.2, §4.4).
//
// Contract (PRD §4.4 "Never block the agent"):
//   - Hard timeout (default 5s) via AbortController.
//   - NEVER throws and NEVER rejects — always resolves to a {@link SendResult}.
//     A failed notification must never block a hook's turn or fail a loop.
//   - Failures are appended to `~/.gocode/notify.log` (size-capped + rotated).
//
// This module owns ONLY the request build + timeout + logging. The CLI `send`
// command (kind-enum validation, flag parsing) and the offline outbox are
// separate tasks; this stays self-contained and dependency-free.
import { promises as fs } from "node:fs";
import path from "node:path";
import {
  builtinDefaultServer,
  gocodeDir,
  readCredentials,
  type PathOpts,
} from "./creds.js";

/** Canonical notification kinds accepted by `/notify/send` (PRD §3.2). */
export const NOTIFY_KINDS = [
  "finished",
  "error",
  "awaiting_input",
  "loop_completed",
  "loop_halted",
  // Ralph/Homer lifecycle kinds (PRD §4 — Notify Human-Gating PRD 2026-06-08).
  // ralph_waiting: offline/quota stall edge — pushed once on the stall edge;
  //   server drops repeats until a resumed/completed/halted re-arms the edge.
  // ralph_resumed: stall recovered, loop running again — NEVER pushed (silent
  //   control event that resets the server-side stall state machine to ARMED).
  "ralph_waiting",
  "ralph_resumed",
] as const;

export type NotifyKind = (typeof NOTIFY_KINDS)[number];

/** True when `value` is one of the canonical {@link NOTIFY_KINDS}. */
export function isNotifyKind(value: unknown): value is NotifyKind {
  return typeof value === "string" && (NOTIFY_KINDS as readonly string[]).includes(value);
}

/** The body posted to `/notify/send` (PRD §3.2). Optional fields are omitted. */
export interface SendPayload {
  kind: NotifyKind;
  title?: string;
  body?: string;
  source?: string;
  project?: string;
  dedupe_key?: string;
  /**
   * The stable `external_chat_id` of a synced IDE transcript. When present it is
   * forwarded as `data.ide_chat_id` so the push deep-links to the read-only
   * synced-transcript viewer on tap (the Flutter side decodes + routes it).
   * Omitted for a normal (non-synced-session) ping so legacy pushes stay
   * `ide_chat_id`-free and fall back to Home (decoder treats absence as null).
   */
  ide_chat_id?: string;
  /**
   * Free-text chat/PRD title folded into the notification BODY as
   * `<project> › <chat> · <body>` so the push names WHICH chat finished (the
   * user's explicit ask). For a per-turn IDE ping this is the synced chat's
   * derived title. Omitted when unknown (body then shows just project + copy).
   */
  chat?: string;
  /**
   * Force the "Autopilot" tray-title badge on. Loop kinds
   * (`loop_completed`/`loop_halted`) are badged automatically server-side, so
   * this is only needed to badge a non-loop kind (e.g. an Autopilot-labelled
   * `finished`). Omitted when false so a normal chat send is never mislabelled.
   */
  autopilot?: boolean;
}

/** Outcome of a send attempt. `ok` reflects delivery to the server (HTTP 2xx). */
export interface SendResult {
  /** True only on a 2xx response. False on any error, timeout, or non-2xx. */
  ok: boolean;
  /** HTTP status code, when a response was received. */
  status?: number;
  /** `sent` count parsed from the server response body, when present. */
  sent?: number;
  /** Human-readable failure reason (also written to the log). */
  error?: string;
}

/**
 * Default PER-ATTEMPT request timeout. Bumped 5s → 12s (2026-06-20): a cold
 * self-hosted OpenHands server reached over Tailscale routinely takes 5-8s to
 * answer its first request after idle, so the old 5s cap silently dropped real
 * `finished` / `awaiting_input` pushes (observed in `notify.log`:
 * "timeout after 5000ms"). 12s comfortably clears a cold-start round-trip while
 * still being a hard cap so a wedged server can never hang a hook's turn.
 */
export const DEFAULT_TIMEOUT_MS = 12000;

/**
 * How many times to ATTEMPT a send before giving up (1 = no retry). A single
 * cold-start timeout or transient network blip used to mean the user got no
 * notification at all; we now retry transient failures (timeout / network /
 * 5xx) with a short backoff so a slow-but-reachable server still delivers.
 * A 4xx (auth / bad request) is permanent and is NOT retried.
 */
export const DEFAULT_MAX_ATTEMPTS = 3;

/** Backoff (ms) applied BEFORE attempt N (index 0 = before the 2nd attempt). */
export const RETRY_BACKOFF_MS: readonly number[] = [500, 1500];

/** Rotate `notify.log` once it grows past this (keeps one `.1` backup). */
export const MAX_LOG_BYTES = 256 * 1024;

export interface SendOptions extends PathOpts {
  /**
   * Explicit, already-resolved server URL. When absent, the credentials file's
   * `server` field is used (callers wanting full --server/env precedence should
   * resolve it first via `resolveServerUrl` and pass it here).
   */
  server?: string;
  /** Injectable fetch (defaults to the global). Lets tests stub the network. */
  fetchImpl?: typeof fetch;
  /** Per-attempt timeout override in ms (defaults to {@link DEFAULT_TIMEOUT_MS}). */
  timeoutMs?: number;
  /**
   * Max send attempts before giving up (defaults to {@link DEFAULT_MAX_ATTEMPTS}).
   * `1` disables retry. Only transient failures (timeout / network / 5xx) are
   * retried; a 4xx is permanent and stops immediately.
   */
  maxAttempts?: number;
  /**
   * Injectable sleep (ms) for the inter-attempt backoff. Defaults to a real
   * `setTimeout`-based delay; tests pass a no-op so the retry path is fast.
   */
  sleepImpl?: (ms: number) => Promise<void>;
  /** Timestamp source for log lines (defaults to ISO now). Eases test asserts. */
  timestamp?: () => string;
}

/** Absolute path to the failure log. */
export function notifyLogPath(opts?: PathOpts): string {
  return path.join(gocodeDir(opts), "notify.log");
}

function errMessage(err: unknown): string {
  if (err instanceof Error) return err.message;
  return String(err);
}

/** Strip trailing slashes so `${server}/path` is always clean. */
function normalizeServer(url: string): string {
  return url.trim().replace(/\/+$/, "");
}

/** Build the JSON body, dropping any undefined/empty optional fields. */
function buildBody(payload: SendPayload): Record<string, string | boolean> {
  const body: Record<string, string | boolean> = { kind: payload.kind };
  for (const field of ["title", "body", "source", "project", "dedupe_key", "ide_chat_id", "chat"] as const) {
    const v = payload[field];
    if (typeof v === "string" && v !== "") body[field] = v;
  }
  // Boolean field — only included when explicitly true so a normal send keeps
  // its minimal body (and the server's `autopilot` default of false applies).
  if (payload.autopilot === true) body.autopilot = true;
  return body;
}

/**
 * Append one line to `~/.gocode/notify.log`. Best-effort: any error here is
 * swallowed — logging must never be the thing that blocks a notification.
 * Rotates to `notify.log.1` once the file exceeds {@link MAX_LOG_BYTES}.
 */
export async function appendLog(line: string, opts?: SendOptions): Promise<void> {
  try {
    await fs.mkdir(gocodeDir(opts), { recursive: true, mode: 0o700 });
    const file = notifyLogPath(opts);
    try {
      const st = await fs.stat(file);
      if (st.size > MAX_LOG_BYTES) {
        // Overwrite any prior backup; keep exactly one rotation.
        await fs.rename(file, `${file}.1`).catch(() => {});
      }
    } catch {
      // No existing log → nothing to rotate.
    }
    const ts = opts?.timestamp ? opts.timestamp() : new Date().toISOString();
    await fs.appendFile(file, `${ts} ${line}\n`);
  } catch {
    // Intentionally silent — see contract above.
  }
}

async function failure(reason: string, opts: SendOptions, extra: Partial<SendResult> = {}): Promise<SendResult> {
  await appendLog(`SEND FAIL: ${reason}`, opts);
  return { ok: false, error: reason, ...extra };
}

/** Real backoff sleep (cancellable-free; the caller never aborts a backoff). */
function defaultSleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

/**
 * Outcome of ONE send attempt, distinguishing PERMANENT failures (4xx — stop
 * retrying) from TRANSIENT ones (timeout / network / 5xx — worth a retry).
 */
interface AttemptOutcome {
  result: SendResult;
  /** True when this failure is worth retrying (timeout / network / 5xx). */
  retriable: boolean;
}

/**
 * Send one push to `/notify/send`, retrying transient failures with a short
 * backoff. Resolves (never rejects) to a {@link SendResult}; callers may treat
 * ANY result as "exit 0".
 *
 * Retry policy (2026-06-20): a single cold-start timeout or transient network
 * blip used to drop the user's notification entirely. We now attempt up to
 * {@link DEFAULT_MAX_ATTEMPTS} times, backing off per {@link RETRY_BACKOFF_MS}
 * between attempts. A 4xx (auth / bad-request) is PERMANENT and stops the loop
 * immediately — retrying it would just burn the hook's time budget. Every
 * attempt's failure is logged so `notify.log` shows the full retry trail.
 */
export async function send(payload: SendPayload, opts: SendOptions = {}): Promise<SendResult> {
  const timeoutMs = opts.timeoutMs ?? DEFAULT_TIMEOUT_MS;
  const fetchImpl = opts.fetchImpl ?? globalThis.fetch;
  // Coerce defensively: a NaN (e.g. a failed CLI numeric parse) must not make
  // `Math.max(1, NaN) === NaN` skip the loop and then throw on `last!.result`.
  const rawAttempts = opts.maxAttempts;
  const maxAttempts =
    typeof rawAttempts === "number" && Number.isFinite(rawAttempts)
      ? Math.max(1, Math.floor(rawAttempts))
      : DEFAULT_MAX_ATTEMPTS;
  const sleep = opts.sleepImpl ?? defaultSleep;

  let creds;
  try {
    creds = await readCredentials(opts);
  } catch (err) {
    return failure(`credentials unreadable: ${errMessage(err)}`, opts);
  }
  if (!creds) {
    return failure("not paired — run `gocode-notify login` first", opts);
  }

  const server = normalizeServer(opts.server ?? creds.server ?? builtinDefaultServer());
  const url = `${server}/api/v1/notify/send`;
  const apiKey = creds.api_key;
  const body = JSON.stringify(buildBody(payload));

  /** One attempt — resolves to an {@link AttemptOutcome}, never throws. */
  const attempt = async (): Promise<AttemptOutcome> => {
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), timeoutMs);
    try {
      const res = await fetchImpl(url, {
        method: "POST",
        headers: {
          "content-type": "application/json",
          authorization: `Bearer ${apiKey}`,
        },
        body,
        signal: controller.signal,
      });

      if (!res.ok) {
        // 5xx is transient (server hiccup / cold start) → retriable.
        // 4xx is permanent (auth / bad request) → do not retry.
        const retriable = res.status >= 500;
        return {
          result: { ok: false, status: res.status, error: `server responded ${res.status} for kind=${payload.kind}` },
          retriable,
        };
      }

      let sent: number | undefined;
      try {
        const json = (await res.json()) as { sent?: unknown };
        if (typeof json?.sent === "number") sent = json.sent;
      } catch {
        // A 2xx with an unparseable body still counts as delivered.
      }
      return { result: { ok: true, status: res.status, sent }, retriable: false };
    } catch (err) {
      // Timeout (aborted) and network errors are both transient → retriable.
      const reason = controller.signal.aborted
        ? `timeout after ${timeoutMs}ms for kind=${payload.kind}`
        : `request failed: ${errMessage(err)}`;
      return { result: { ok: false, error: reason }, retriable: true };
    } finally {
      clearTimeout(timer);
    }
  };

  let last: AttemptOutcome | undefined;
  for (let i = 0; i < maxAttempts; i++) {
    if (i > 0) {
      // Backoff before this retry. Clamp to the last defined step for any
      // attempt count beyond the table so a larger `maxAttempts` still works.
      const backoff = RETRY_BACKOFF_MS[Math.min(i - 1, RETRY_BACKOFF_MS.length - 1)] ?? 0;
      await sleep(backoff);
    }
    last = await attempt();
    if (last.result.ok) {
      // Note the recovery in the log when an earlier attempt had failed, so a
      // "it worked on retry 2" story is visible in notify.log.
      if (i > 0) {
        await appendLog(`SEND OK on attempt ${i + 1}/${maxAttempts} for kind=${payload.kind}`, opts);
      }
      return last.result;
    }
    // Log every failed attempt so the retry trail is diagnosable.
    const willRetry = last.retriable && i < maxAttempts - 1;
    await appendLog(
      `SEND FAIL (attempt ${i + 1}/${maxAttempts}${willRetry ? ", will retry" : ""}): ${last.result.error}`,
      opts,
    );
    // Permanent failure (4xx) — stop immediately, retrying can't help.
    if (!last.retriable) break;
  }

  // All attempts exhausted (or a permanent failure). `last` is always set here
  // because the loop runs at least once (maxAttempts >= 1).
  return last!.result;
}
