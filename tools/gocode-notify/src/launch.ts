// Internal launch() — the single code path every desktop trigger (CLI / MCP)
// funnels through to POST `/api/v1/notify/launch`, which starts a server-side
// Autopilot loop for the `gck_` key's bound user (Remote Autopilot Launch PRD
// §4.1). It mirrors `send()` as the shared core (PRD §4 "all three funnel
// through the same internal launch()").
//
// Contract (PRD §4.2 / §4.3 "launch is explicit, not fire-and-forget"):
//   - Reads the `gck_` key from `~/.gocode/credentials` (same path as `send()`).
//   - Resolves the server URL with full precedence (flag → env → creds →
//     default) via `resolveServerUrl`.
//   - Auto-detects the IDE label (best-effort, label only, falls back to "ide").
//   - POSTs the task/PRD; on success returns the 202 projection
//     `{ ok, loop_id?, project_id?, conversation_id?, prd_title?, origin?,
//     deep_link? }`; on any failure returns `{ ok: false, error }`.
//   - NEVER throws / rejects — always resolves to a {@link LaunchResult}. The
//     CLI/MCP layer decides the exit code / how to relay it (unlike `send`,
//     launch reports real failures with a non-zero exit, but the *core* still
//     returns a result rather than throwing).
//   - Does NOT queue to the offline outbox — a stale launch surfacing hours
//     later would be surprising and could duplicate work (PRD §4.2).
//
// Failures are appended to `~/.gocode/notify.log` (the same trail `send` uses).
// Zero runtime deps — Node built-ins only, matching the package rule.
import {
  builtinDefaultServer,
  readCredentials,
  resolveServerUrl,
  type PathOpts,
} from "./creds.js";
import { appendLog } from "./send.js";

/** The launch endpoint path on the notify router (PRD §3.2). */
export const LAUNCH_PATH = "/api/v1/notify/launch";

/**
 * Default request timeout. Longer than `send`'s 5s hard cap because the server
 * may run a PRD-synthesis turn before spawning the loop (PRD §3.2 step 5). Still
 * bounded so a wedged server can never hang the desktop agent indefinitely.
 */
export const DEFAULT_LAUNCH_TIMEOUT_MS = 30_000;

/**
 * Canonical IDE labels the server understands (PRD §3.2). The label is sanitized
 * + capped server-side; this is just the best-effort client classification.
 */
export const IDE_LABEL_FALLBACK = "ide";

/**
 * The high-level launch inputs (body-shaped). Exactly one of `message` /
 * `prdMarkdown` must be supplied (validated locally AND server-side). Field
 * names map to the `/notify/launch` request body (PRD §3.2); `prdMarkdown` is
 * the RAW markdown — launch() base64-encodes it for the wire.
 */
export interface LaunchInput {
  /** Plain-language task → the server synthesize→loop path. */
  message?: string;
  /** A pre-written checkbox PRD (RAW markdown; base64-encoded onto the wire). */
  prdMarkdown?: string;
  /** Optional filename label for a supplied PRD. */
  prdFilename?: string;
  /** Optional `owner/repo` context for synthesis / the loop target. */
  selectedRepository?: string;
  /** Optional branch suffix the loop pushes to. */
  branchSuffix?: string;
  /** Optional runner-kind override (server validates against its allow-list). */
  runnerKind?: string;
  /** Optional LlmProfile name override. */
  modelOverride?: string;
  /**
   * Explicit IDE label override. When absent/blank, {@link detectIdeLabel}
   * classifies the runtime from the environment.
   */
  ide?: string;
}

/** Infra options for {@link launch} (path / server / fetch / timeout / env). */
export interface LaunchOptions extends PathOpts {
  /**
   * Already-resolved server URL. When set it is used verbatim (test/override
   * convenience). When absent, the URL is resolved via {@link resolveServerUrl}
   * using {@link serverFlag} + the live `GOCODE_SERVER` env + the creds file.
   */
  server?: string;
  /** The `--server` CLI flag, fed into the resolveServerUrl precedence chain. */
  serverFlag?: string;
  /** Injectable fetch (defaults to the global). Lets tests stub the network. */
  fetchImpl?: typeof fetch;
  /** Timeout override in ms (defaults to {@link DEFAULT_LAUNCH_TIMEOUT_MS}). */
  timeoutMs?: number;
  /** Timestamp source for log lines (defaults to ISO now). Eases test asserts. */
  timestamp?: () => string;
  /** Environment used for IDE detection (defaults to `process.env`). */
  env?: NodeJS.ProcessEnv;
}

/** Outcome of a launch attempt. `ok` is true only on the 202 from the server. */
export interface LaunchResult {
  /** True only on a 2xx (202) response. False on any error or non-2xx. */
  ok: boolean;
  /** HTTP status code, when a response was received. */
  status?: number;
  /** The spawned loop's id (from the 202 projection). */
  loop_id?: string;
  /** The server-generated conversation id, doubling as the loop's project id. */
  project_id?: string;
  /** Same value as `project_id` (a Ralph project IS its conversation). */
  conversation_id?: string;
  /** The PRD's title (sanitized server-side), for relaying to the user. */
  prd_title?: string;
  /** The server-forced origin label (`ide-launch`). */
  origin?: string;
  /** Deep link that opens the conversation/Autopilot view in the app. */
  deep_link?: string;
  /** The IDE label that was sent (detected or explicit), for relaying/asserts. */
  ide?: string;
  /** Human-readable failure reason (also written to the log). */
  error?: string;
}

function errMessage(err: unknown): string {
  if (err instanceof Error) return err.message;
  return String(err);
}

/** Strip trailing slashes so `${server}${path}` is always clean. */
function normalizeServer(url: string): string {
  return url.trim().replace(/\/+$/, "");
}

/** True when `env` has any key beginning with `prefix` (case-sensitive). */
function hasEnvPrefix(env: NodeJS.ProcessEnv, prefix: string): boolean {
  for (const key of Object.keys(env)) {
    if (key.startsWith(prefix) && env[key] !== undefined && env[key] !== "") {
      return true;
    }
  }
  return false;
}

/**
 * Best-effort classify the IDE the agent runs in from its environment (PRD
 * §4.1). Cursor exports `CURSOR_*`, Claude Code `CLAUDECODE`/`CLAUDE_*`, OpenCode
 * `OPENCODE_*`. Returns one of the canonical labels (`cursor` / `claude_code` /
 * `opencode`) or {@link IDE_LABEL_FALLBACK} when none is recognised. Never throws.
 */
export function detectIdeLabel(env: NodeJS.ProcessEnv = process.env): string {
  // Claude Code sets CLAUDECODE=1 plus assorted CLAUDE_* vars.
  if (env.CLAUDECODE || hasEnvPrefix(env, "CLAUDE_CODE") || hasEnvPrefix(env, "CLAUDE")) {
    return "claude_code";
  }
  if (hasEnvPrefix(env, "CURSOR")) return "cursor";
  if (hasEnvPrefix(env, "OPENCODE")) return "opencode";
  return IDE_LABEL_FALLBACK;
}

/**
 * Build the JSON request body for `/notify/launch`. Exactly one of `message` /
 * `prd_markdown` is included; `prd_markdown` is base64-encoded from the raw
 * input. Optional fields are dropped when unset. The server forces `origin`
 * itself (its schema is `extra="forbid"`), so we never send it — including it
 * would be rejected with a 422.
 */
function buildBody(input: LaunchInput, ide: string): Record<string, string> {
  const body: Record<string, string> = {};
  if (input.message && input.message.trim() !== "") {
    body.message = input.message;
  } else if (input.prdMarkdown && input.prdMarkdown !== "") {
    body.prd_markdown = Buffer.from(input.prdMarkdown, "utf8").toString("base64");
  }
  const optional: Array<[keyof LaunchInput, string]> = [
    ["prdFilename", "prd_filename"],
    ["selectedRepository", "selected_repository"],
    ["branchSuffix", "branch_suffix"],
    ["runnerKind", "runner_kind"],
    ["modelOverride", "model_override"],
  ];
  for (const [from, to] of optional) {
    const v = input[from];
    if (typeof v === "string" && v.trim() !== "") body[to] = v;
  }
  if (ide && ide.trim() !== "") body.ide = ide;
  return body;
}

async function failure(
  reason: string,
  opts: LaunchOptions,
  extra: Partial<LaunchResult> = {},
): Promise<LaunchResult> {
  await appendLog(`LAUNCH FAIL: ${reason}`, opts);
  return { ok: false, error: reason, ...extra };
}

/** Pull a readable reason out of a FastAPI error body (`{detail: ...}`). */
function extractDetail(parsed: unknown): string | undefined {
  if (typeof parsed !== "object" || parsed === null) return undefined;
  const detail = (parsed as { detail?: unknown }).detail;
  if (typeof detail === "string") return detail;
  if (detail && typeof detail === "object") {
    const reason = (detail as { reason?: unknown }).reason;
    const text = (detail as { detail?: unknown }).detail;
    const parts = [reason, text].filter((p): p is string => typeof p === "string");
    if (parts.length) return parts.join(": ");
    try {
      return JSON.stringify(detail);
    } catch {
      return undefined;
    }
  }
  return undefined;
}

/**
 * Launch a server-side Autopilot loop. Resolves (never rejects) to a
 * {@link LaunchResult}. The caller is responsible for exit code / messaging.
 */
export async function launch(
  input: LaunchInput,
  opts: LaunchOptions = {},
): Promise<LaunchResult> {
  const timeoutMs = opts.timeoutMs ?? DEFAULT_LAUNCH_TIMEOUT_MS;
  const fetchImpl = opts.fetchImpl ?? globalThis.fetch;
  const env = opts.env ?? process.env;

  // Local exactly-one-of guard — gives the CLI/MCP a clear error before any
  // network round-trip (the server enforces the same rule with a 422).
  const hasMessage = !!(input.message && input.message.trim() !== "");
  const hasPrd = !!(input.prdMarkdown && input.prdMarkdown !== "");
  if (hasMessage === hasPrd) {
    const reason = hasMessage
      ? "provide either a task message OR a PRD, not both"
      : "a task message or PRD is required";
    return failure(reason, opts);
  }

  let creds;
  try {
    creds = await readCredentials(opts);
  } catch (err) {
    return failure(`credentials unreadable: ${errMessage(err)}`, opts);
  }
  if (!creds) {
    return failure("not paired — run `gocode-notify login` first", opts);
  }

  const server = normalizeServer(
    opts.server ?? (await resolveServerUrl(opts.serverFlag, opts)) ?? builtinDefaultServer(),
  );
  const url = `${server}${LAUNCH_PATH}`;

  const ide = input.ide && input.ide.trim() !== "" ? input.ide.trim() : detectIdeLabel(env);

  const controller = new AbortController();
  const timer = setTimeout(() => controller.abort(), timeoutMs);
  try {
    const res = await fetchImpl(url, {
      method: "POST",
      headers: {
        "content-type": "application/json",
        authorization: `Bearer ${creds.api_key}`,
      },
      body: JSON.stringify(buildBody(input, ide)),
      signal: controller.signal,
    });

    if (!res.ok) {
      let detail: string | undefined;
      try {
        detail = extractDetail(await res.json());
      } catch {
        // Non-JSON / empty error body — fall back to the bare status.
      }
      const suffix = detail ? `: ${detail}` : "";
      return failure(`server responded ${res.status}${suffix}`, opts, {
        status: res.status,
      });
    }

    let parsed: Record<string, unknown> = {};
    try {
      parsed = (await res.json()) as Record<string, unknown>;
    } catch {
      // A 2xx with an unparseable body still counts as launched, but we have no
      // ids to relay — surface that rather than pretending we got the projection.
      return { ok: true, status: res.status, ide };
    }

    const str = (k: string): string | undefined =>
      typeof parsed[k] === "string" ? (parsed[k] as string) : undefined;

    return {
      ok: true,
      status: res.status,
      loop_id: str("loop_id"),
      project_id: str("project_id"),
      conversation_id: str("conversation_id"),
      prd_title: str("prd_title"),
      origin: str("origin"),
      deep_link: str("deep_link"),
      ide,
    };
  } catch (err) {
    const reason = controller.signal.aborted
      ? `timeout after ${timeoutMs}ms`
      : `request failed: ${errMessage(err)}`;
    return failure(reason, opts);
  } finally {
    clearTimeout(timer);
  }
}
