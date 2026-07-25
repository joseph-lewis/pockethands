// `gocode-notify on-stop` — the single end-of-turn dispatcher (PRD §2.2).
//
// This is the ONE command the runtime stop hooks call (Cursor `stop`, Claude
// `Stop`). It exists to guarantee EXACTLY ONE notification per turn while
// keeping auto-push and the plain "finished" ping from ever firing together:
//
//   1. Derive this repo's identity (§2.5) — for settings resolution + the
//      notification's `project` label.
//   2. Resolve the merged Notify settings for the repo (§2.1 step 1 / §3.6) via
//      the 60s-TTL cache in `config.ts` (fail-safe: auto-push OFF when nothing
//      is known).
//   3. Branch:
//        • `auto_push.enabled === true` → run the `push-on-stop` git flow
//          (`push.ts`), which sends its OWN finished/error notification carrying
//          the commit summary. The plain `send` is SUPPRESSED for this turn.
//        • otherwise → run the existing `send --kind finished` flow exactly as
//          the hook did before this dispatcher existed.
//
// Backward-compatible: `send`, `test`, `push-on-stop` stay independently
// callable for power users + tests. Existing installs upgrade their hook to call
// `on-stop` on the next `setup`/`--force` (PRD §2.2).
//
// Best-effort + total: like every hook entry, it NEVER throws and ALWAYS maps to
// process exit 0 (PRD §0.5 "Never block the agent"). Every side-effecting dep is
// injectable so the dispatcher is unit-testable with zero network / git / fs.
//
// Zero runtime deps — Node built-ins only, matching the package's zero-dep rule.
import path from "node:path";
import { promises as fs } from "node:fs";
import { createHash } from "node:crypto";
import { resolveNotifySettings, type ResolveResult } from "./config.js";
import { deriveRepoIdentity, type RepoIdentity } from "./repo_key.js";
import {
  pushOnStop,
  type PushOnStopOptions,
  type PushResult,
  type ResolvedPushSettings,
} from "./push.js";
import { appendLog, send, type SendPayload, type SendResult, type NotifyKind } from "./send.js";
import { checkDedupLock, type DedupDecision } from "./dedup_lock.js";
import type { NotifySettings } from "./settings.js";
import type { PathOpts } from "./creds.js";
import {
  notifyDesktop,
  type DesktopPayload,
  type DesktopResult,
  type ClickTarget,
} from "./desktop_notify.js";
import { decorateTitle, decorateBody } from "./notify_copy.js";

/** Which branch the dispatcher took for this turn. */
export type OnStopMode =
  | "push" // auto-push enabled → delegated to the push-on-stop git flow
  | "send" // auto-push disabled → plain `finished` notification
  | "deduped" // client fast-path saw a fresh cross-source lock → sent nothing
  | "embedded-claude-suppressed" // Cursor imported a Claude hook → Cursor hook owns it
  | "autopilot-suppressed" // an Autopilot loop owns the turn → sent nothing (T-N7)
  | "aborted-suppressed" // user pressed Stop/interrupt → sent nothing (2026-06-13)
  | "dry-run-send"; // --dry-run with auto-push off → reported, sent nothing

/** Structured result of {@link onStop}. Always resolved; the caller exits 0. */
export interface OnStopResult {
  mode: OnStopMode;
  /** How the settings were resolved (network | cache | default) — for logging. */
  settingsSource: ResolveResult["source"];
  /** The push flow's result, when `mode === "push"`. */
  push?: PushResult;
  /** The plain-send result, when `mode === "send"`. */
  send?: SendResult;
  /** The branded desktop banner result, when one was fired (PRD §3). */
  desktop?: DesktopResult;
  /** The repo identity used for resolution + the `project` label. */
  repo?: RepoIdentity;
  /** Human-readable note — also written to the log. */
  detail?: string;
}

/** The `resolveNotifySettings` shape this dispatcher depends on (stubbed in tests). */
export type ResolveSettingsFn = (
  opts: Parameters<typeof resolveNotifySettings>[0],
) => Promise<ResolveResult>;

/** The `deriveRepoIdentity` shape this dispatcher depends on (stubbed in tests). */
export type DeriveRepoFn = (cwd?: string) => Promise<RepoIdentity>;

/** The `pushOnStop` shape this dispatcher depends on (stubbed in tests). */
export type PushFn = (opts: PushOnStopOptions) => Promise<PushResult>;

/** The `send` shape this dispatcher depends on (stubbed in tests). */
export type SendFn = (payload: SendPayload) => Promise<SendResult>;

/** The `checkDedupLock` shape this dispatcher depends on (stubbed in tests). */
export type DedupCheckFn = (
  opts: Parameters<typeof checkDedupLock>[0],
) => Promise<DedupDecision>;

/** The `notifyDesktop` shape this dispatcher depends on (stubbed in tests). */
export type DesktopFn = (
  payload: DesktopPayload,
  opts: Parameters<typeof notifyDesktop>[1],
) => Promise<DesktopResult>;

/** Options for {@link onStop}. All side-effecting deps are injectable for tests. */
export interface OnStopOptions extends PathOpts {
  /** Agent source string, e.g. `cursor` | `claude_code` | `opencode`. */
  source?: string;
  /** Repo root. Defaults to `process.cwd()`. */
  cwd?: string;
  /** dedupe_key forwarded to whichever notification fires (per-turn coalescing). */
  dedupeKey?: string;
  /** Resolved server URL forwarded to settings resolution + send/push. */
  server?: string;
  /** Print what it WOULD do — no git writes, no notification (PRD §2.1 --dry-run). */
  dryRun?: boolean;
  /** Injectable fetch forwarded to settings resolution + send/push. */
  fetchImpl?: typeof fetch;
  /** Network timeout (ms) forwarded downstream. */
  timeoutMs?: number;
  /**
   * Client cross-source dedup window (ms) for the fast-path lock (T-N2). When
   * omitted, {@link checkDedupLock} resolves it from `GOCODE_NOTIFY_DEDUP_WINDOW_S`
   * (seconds) or the 8s default — matching the server. `<= 0` disables it.
   */
  dedupWindowMs?: number;
  /** Cache TTL (ms) for settings resolution (default 60s, via `config.ts`). */
  ttlMs?: number;
  /** Clock source for the settings cache TTL (defaults to `Date.now`). */
  now?: () => number;
  /** Timestamp source for log lines (defaults to ISO now). */
  timestamp?: () => string;
  /**
   * Environment used to detect the Autopilot-owns-turn marker (T-N7). Defaults to
   * `process.env`. Injectable so tests can flip {@link AUTOPILOT_OWNS_TURN_ENV}
   * without mutating the real process environment.
   */
  env?: NodeJS.ProcessEnv;
  /**
   * Raw stdin JSON from the Cursor `stop` hook (T-CUR1 / PRD §8.5). When present
   * and parseable, the dispatcher maps `status` to the right kind:
   *   - `completed`  → `finished`          (clean turn completion)
   *   - `aborted`    → `finished`          (user pressed Stop — NOT a question; 2026-06-13)
   *   - `error`      → `error`              (agent hit an error)
   * Back-compatible: absent/unparseable/unrecognised status → `finished`.
   * Only used by the plain-send path (auto-push handles its own notification kind).
   */
  hookStdin?: string;

  // ── injectable dependencies (defaulted to the real implementations) ──
  /** Settings resolver. Defaults to {@link resolveNotifySettings}. */
  resolveSettings?: ResolveSettingsFn;
  /** Repo-identity resolver. Defaults to {@link deriveRepoIdentity}. */
  deriveRepo?: DeriveRepoFn;
  /** Auto-push flow. Defaults to {@link pushOnStop}. */
  pushImpl?: PushFn;
  /** Plain notification sender. Defaults to the real {@link send}. */
  sendImpl?: SendFn;
  /** Client cross-source dedup check. Defaults to {@link checkDedupLock}. */
  dedupCheck?: DedupCheckFn;
  /** Branded desktop banner. Defaults to {@link notifyDesktop}. */
  notifyDesktopImpl?: DesktopFn;
  /** Best-effort logger. Defaults to appending to `~/.gocode/notify.log`. */
  log?: (line: string) => void | Promise<void>;
}

/**
 * The `status` values Cursor emits in the `stop` hook's stdin JSON (PRD §8.5).
 * Cursor docs: `'completed' | 'aborted' | 'error'` (2026-06).
 */
export type CursorStopStatus = "completed" | "aborted" | "error";

/**
 * Parse the Cursor `stop` hook stdin JSON and extract the `status` field.
 * Best-effort: returns `undefined` on absent/empty/unparseable input or when the
 * `status` field is missing, so the caller falls back to `finished` gracefully.
 * Never throws.
 */
export function parseCursorStopStatus(stdin: string | undefined): CursorStopStatus | undefined {
  if (!stdin || stdin.trim() === "") return undefined;
  try {
    const parsed = JSON.parse(stdin) as unknown;
    if (
      typeof parsed === "object" &&
      parsed !== null &&
      "status" in parsed &&
      typeof (parsed as Record<string, unknown>).status === "string"
    ) {
      const s = (parsed as Record<string, string>).status;
      if (s === "completed" || s === "aborted" || s === "error") return s;
    }
  } catch {
    // Unparseable stdin → fall back to `finished` (back-compat)
  }
  return undefined;
}

/**
 * Map a Cursor `stop` status to the appropriate {@link NotifyKind} (T-CUR1 / PRD §8.5;
 * `aborted` reclassified 2026-06-13):
 *   - `completed`  → `finished`   (agent turned cleanly)
 *   - `aborted`    → `finished`   (FALLBACK kind only — see note; the live path
 *                                  SUPPRESSES aborted before it reaches a kind)
 *   - `error`      → `error`      (agent hit an error)
 *   - `undefined`  → `finished`   (back-compat: absent/unrecognised)
 *
 * WHY `aborted` is special:
 * Cursor's `stop` hook fires `status: "aborted"` when the user **manually presses
 * the Stop button** to interrupt a turn mid-prompt — a RELIABLE "the human stopped
 * it on purpose" signal (distinct from `completed`). The original T-CUR1 design
 * (2026-06-08) mapped `aborted → awaiting_input` as a stand-in for a needs-input
 * event, which fired a false **"Agent needs you"** question push on every manual
 * interrupt (2026-06-13 bug report). Per the user's follow-up, a manual stop must
 * send **NO notification at all** — so {@link shouldSuppressAbortedStop} short-
 * circuits the Cursor `aborted` case in {@link onStop} BEFORE this kind is used.
 * This function therefore only returns `finished` for `aborted` as a defensive
 * fallback (e.g. a caller that bypasses the suppression gate) — never a question.
 *
 * Real "agent needs you" pings are unaffected: Claude Code still fires its
 * dedicated `Notification → awaiting_input` hook (a genuine needs-input signal),
 * and the correct Cursor real-question signal is the future `AskQuestion`
 * `postToolUse` hook (PRD §8.5 T-CUR3), NOT this `aborted` stand-in.
 */
export function cursorStopStatusToKind(status: CursorStopStatus | undefined): NotifyKind {
  switch (status) {
    case "completed":
      return "finished";
    case "aborted":
      // Defensive fallback only — the live onStop path SUPPRESSES aborted before
      // reaching here (shouldSuppressAbortedStop). Never a question. (2026-06-13)
      return "finished";
    case "error":
      return "error";
    default:
      return "finished"; // back-compat: absent/unrecognised → finished
  }
}

/**
 * True when this stop turn is a user-initiated interrupt we should send NO
 * notification for (2026-06-13). Today this is ONLY the Cursor `stop` hook
 * reporting `status: "aborted"` — the one runtime that gives a reliable
 * "the human pressed Stop" discriminator distinct from a normal completion.
 *
 * Claude Code and OpenCode are intentionally NOT suppressible here: their
 * end-of-turn hooks (`Stop` / `session.idle` / `session.status`) fire identically
 * for a normal completion AND a manual stop with no field to tell them apart, so
 * suppressing would also eat their legitimate `finished` pings. They keep the
 * `finished` fallback (the user's explicit "if not possible, just send a DONE
 * notification instead"). Real questions are unaffected on every runtime (Claude's
 * separate `Notification` hook; the future Cursor `AskQuestion` hook).
 *
 * Pure — no I/O. Returns false for any non-Cursor source or any non-aborted
 * status so a normal `completed`/`error`/absent turn always notifies as before.
 */
export function shouldSuppressAbortedStop(
  source: string | undefined,
  status: CursorStopStatus | undefined,
): boolean {
  return source === "cursor" && status === "aborted";
}

/**
 * True when Cursor's third-party compatibility layer is executing a Claude Code
 * hook. Cursor imports `~/.claude/settings.json` hooks and maps `Stop` to its own
 * `stop` event, but keeps the Claude command's `--source claude_code`. Without
 * this payload-aware gate, enabling standalone Claude hooks causes both Cursor's
 * native stop hook and the imported Claude Stop hook to notify for one Cursor
 * turn.
 *
 * Cursor documents `cursor_version` on every hook payload; standalone Claude
 * Code does not emit it. That is the narrow, positive discriminator. We do not
 * infer Cursor from paths, environment, or model names, so a real Claude CLI
 * turn keeps notifying even when launched from a terminal inside Cursor.
 */
export function isClaudeHookImportedByCursor(
  source: string | undefined,
  hookStdin: string | undefined,
): boolean {
  if (source !== "claude_code" || !hookStdin || hookStdin.trim() === "") return false;
  try {
    const parsed = JSON.parse(hookStdin) as unknown;
    if (!parsed || typeof parsed !== "object") return false;
    const cursorVersion = (parsed as Record<string, unknown>).cursor_version;
    return typeof cursorVersion === "string" && cursorVersion.trim() !== "";
  } catch {
    return false;
  }
}

/**
 * Human-readable label for a notification kind, used in the desktop banner body
 * (PRD §3). Mirrors the phone notification's tone so the computer banner reads
 * the same. Falls back to the raw kind for any future/unknown value.
 */
export function kindLabel(kind: NotifyKind): string {
  switch (kind) {
    case "finished":
      return "Finished";
    case "error":
      return "Error";
    case "awaiting_input":
      return "Needs your input";
    case "loop_completed":
      return "Autopilot finished";
    case "loop_halted":
      return "Autopilot halted — needs you";
    case "ralph_waiting":
      return "Autopilot waiting";
    default:
      return String(kind);
  }
}

/**
 * Map a notification `source` (the IDE that raised the turn) to the macOS app
 * name `open -a <app>` should launch, and the Windows process name. Returns
 * undefined for non-IDE / unknown sources so the banner is display-only rather
 * than opening the wrong thing. We intentionally cover ONLY the editors that run
 * a stop hook (Cursor / Claude Code / OpenCode) — Autopilot/Ralph/Homer loops
 * have no local IDE window to focus, and `manual`/webhook sources aren't IDEs.
 */
export function ideAppNameFor(source: string | undefined): string | undefined {
  if (!source) return undefined;
  switch (source.trim().toLowerCase()) {
    case "cursor":
      return "Cursor";
    case "claude":
    case "claude_code":
      // Claude Code is a CLI inside a terminal/VS Code; "Visual Studio Code" is
      // the closest reliable window to focus when it runs inside VS Code. When
      // it runs in a bare terminal there is no stable app to open, so callers
      // fall back gracefully (the click just no-ops rather than mis-opening).
      return "Visual Studio Code";
    case "opencode":
      return "Visual Studio Code";
    default:
      return undefined;
  }
}

/**
 * Build the best-effort click target for the desktop banner (PRD §3.6): clicking
 * the banner opens the IDE window for the project at `cwd`. Returns undefined
 * when we can't name an IDE for `source` (then the banner is display-only — a
 * graceful no-click, never a dead/mis-routed click). The `cwd` is the project
 * directory the agent ran in, so `open -a <ide> <cwd>` focuses (or opens) that
 * IDE on the right project window. `ideChatId` is carried for future use (deep
 * link to the exact chat) but not required to open the window.
 */
export function clickTarget(
  source: string | undefined,
  cwd: string,
  _ideChatId?: string,
): ClickTarget | undefined {
  const app = ideAppNameFor(source);
  if (!app) return undefined;
  const projectPath = cwd && cwd.trim() !== "" ? cwd : undefined;
  if (!projectPath) return undefined;
  return { app, projectPath };
}

/** Slice the merged settings down to what the push flow consumes. */
function toPushSettings(settings: NotifySettings): ResolvedPushSettings {
  return {
    auto_push: settings.auto_push,
    commit_message: settings.commit_message,
  };
}

/**
 * Resolve the `project` label for a per-turn ping (T-N4 / PRD §3.4). Prefers the
 * derived repo identity's `repo_label`; when that is blank — the repo-derive
 * threw (so `repo` is undefined) or a non-git cwd produced an empty label — falls
 * back to the cwd basename so the phone ALWAYS shows SOMETHING ("better-than-
 * nothing"). Returns `undefined` only when even the basename is empty (e.g. cwd
 * is the filesystem root), so the caller still omits the field gracefully.
 */
export function projectLabel(
  repo: RepoIdentity | undefined,
  cwd: string,
): string | undefined {
  const label = repo?.repo_label?.trim();
  // The user wants the plain project/folder name (e.g. "alerc8"), not the
  // `owner/repo` form. `repo_label` from a git origin is `owner/repo`, and the
  // `local:` fallback already strips the prefix in deriveRepoIdentity — so take
  // the LAST path segment as the display name. Guard against a trailing slash.
  if (label) {
    const lastSeg = label.replace(/\/+$/, "").split("/").pop()?.trim();
    if (lastSeg) return lastSeg;
    return label;
  }
  // Fall back to the cwd basename — but SKIP tool/config dot-dirs. The stop hook
  // can run with a cwd inside `.cursor` (or `.git`, `.vscode`, …), whose basename
  // would otherwise become the project name and render as "Cursor · .cursor"
  // (the IDE name shown twice). Walk up past any leading-dot segment to the first
  // real project folder so the label is the actual repo dir, not its tooling dir.
  let dir = path.resolve(cwd);
  for (let i = 0; i < 6; i++) {
    const base = path.basename(dir).trim();
    if (!base) break; // reached filesystem root
    if (!base.startsWith(".")) return base; // first non-dot folder wins
    const parent = path.dirname(dir);
    if (parent === dir) break; // no more parents
    dir = parent;
  }
  return undefined;
}

/**
 * The project root the stop hook should reason about. Cursor (and Claude) run
 * stop hooks with `process.cwd()` set to the IDE's hook/config dir (e.g.
 * `~/.cursor`), NOT the user's open project — so deriving the repo from the bare
 * cwd yields ".cursor" instead of the real repo (the bug in the 2026-06-12
 * screenshot). The hook stdin, however, carries the real workspace root. Prefer
 * it (mirrors what `@trygocode/sync` already does), falling back to the cwd only
 * when the stdin omits it.
 *
 * Accepts the same field spellings sync consumes:
 * `workspace_path` / `workspaceRoots[0]` / `workspace_roots[0]` / `cwd` /
 * `workspaceFolders[0].path|uri`. Returns undefined when nothing usable is
 * present, so the caller keeps the process cwd.
 */
export function workspaceRootFromHookStdin(
  hookStdin: string | undefined,
): string | undefined {
  if (!hookStdin || hookStdin.trim() === "") return undefined;
  let p: Record<string, unknown>;
  try {
    p = JSON.parse(hookStdin) as Record<string, unknown>;
  } catch {
    return undefined;
  }
  const str = (v: unknown): string | undefined =>
    typeof v === "string" && v.trim() !== "" ? v.trim() : undefined;
  const firstOf = (v: unknown): string | undefined => {
    if (Array.isArray(v) && v.length > 0) {
      const f = v[0];
      if (typeof f === "string") return str(f);
      if (f && typeof f === "object") {
        const o = f as Record<string, unknown>;
        // VS Code/Cursor sometimes use {path} or {uri: "file:///…"}.
        return str(o.path) ?? str(o.fsPath) ?? fromFileUri(str(o.uri));
      }
    }
    return undefined;
  };
  return (
    str(p.workspace_path) ??
    str(p.workspacePath) ??
    firstOf(p.workspaceRoots) ??
    firstOf(p.workspace_roots) ??
    firstOf(p.workspaceFolders) ??
    str(p.cwd) ??
    undefined
  );
}

/** Convert a `file:///abs/path` URI to a plain path; passthrough otherwise. */
function fromFileUri(uri: string | undefined): string | undefined {
  if (!uri) return undefined;
  if (uri.startsWith("file://")) {
    try {
      return decodeURIComponent(new URL(uri).pathname) || undefined;
    } catch {
      return undefined;
    }
  }
  return uri;
}

/**
 * Derive the SAME stable `external_chat_id` that `@trygocode/sync` assigns to a
 * synced transcript, so a per-turn notification can deep-link straight to that
 * chat on tap. MUST stay byte-identical to gocode-sync's `deriveExternalChatId`:
 * sha256 of `source\0(lower workspace)\0(session)`, first 32 hex chars.
 *
 * We re-derive (rather than import gocode-sync) because notify is a separate
 * zero-dep package; the hash is tiny and pinned by a parity test.
 */
export function deriveIdeChatId(input: {
  source: string;
  workspacePath: string;
  ideSessionId: string;
}): string {
  const basis = [
    input.source.toLowerCase().trim(),
    input.workspacePath.toLowerCase().trim(),
    input.ideSessionId.trim(),
  ].join("\u0000");
  return createHash("sha256").update(basis).digest("hex").slice(0, 32);
}

/**
 * Best-effort: from the Cursor/Claude stop-hook stdin JSON + cwd, compute the
 * synced chat's `external_chat_id` so the notification deep-links to it. Returns
 * undefined when the payload lacks a stable session id (then the push falls back
 * to Home, exactly as before). Never throws.
 *
 * Session id resolution mirrors the capture adapters:
 *   - Cursor: `conversation_id` / `conversationId`, else the `transcript_path`
 *     filename (minus `.jsonl`).
 *   - Claude: `session_id` / `sessionId`, else the `transcript_path` filename.
 * Workspace mirrors capture: payload workspace/cwd, else the hook cwd.
 */
export function ideChatIdFromHookStdin(
  source: string,
  cwd: string,
  hookStdin: string | undefined,
): string | undefined {
  if (!hookStdin || hookStdin.trim() === "") return undefined;
  let p: Record<string, unknown>;
  try {
    const parsed = JSON.parse(hookStdin) as unknown;
    if (!parsed || typeof parsed !== "object") return undefined;
    p = parsed as Record<string, unknown>;
  } catch {
    return undefined;
  }
  const str = (...vals: unknown[]): string | undefined => {
    for (const v of vals) if (typeof v === "string" && v.trim() !== "") return v;
    return undefined;
  };
  const transcriptPath = str(p.transcript_path, p.transcriptPath);
  const sessionFromPath = transcriptPath
    ? path.basename(transcriptPath).replace(/\.jsonl$/i, "") || undefined
    : undefined;
  const ideSessionId = str(
    p.conversation_id,
    p.conversationId,
    p.session_id,
    p.sessionId,
    sessionFromPath,
  );
  if (!ideSessionId) return undefined;
  // CRITICAL parity: the deep-link id hashes the workspace, and gocode-sync hashes
  // the SAME workspace when it stores the chat — they MUST agree or a tapped push
  // hits "Chat not found". gocode-sync resolves the workspace from Cursor's REAL
  // field `workspace_roots` (snake_case), so we MUST read it here too. Reuse
  // workspaceRootFromHookStdin (which already prefers workspace_roots and every
  // spelling) so the two packages can never drift. Fall back to camelCase / cwd
  // for older Cursor builds, then the process cwd.
  const workspacePath =
    workspaceRootFromHookStdin(hookStdin) ??
    str(
      p.workspace_path,
      Array.isArray((p as Record<string, unknown>).workspace_roots)
        ? ((p as Record<string, unknown>).workspace_roots as string[])[0]
        : undefined,
      Array.isArray(p.workspaceRoots) ? (p.workspaceRoots[0] as string) : undefined,
      p.cwd,
      cwd,
    );
  if (!workspacePath) return undefined;
  // The capture side stores `source: "cursor" | "claude_code"`; the hook passes
  // `--source cursor|claude_code`, so they already match. Normalise just in case.
  const normSource = source === "claude" ? "claude_code" : source;
  return deriveIdeChatId({
    source: normSource,
    workspacePath: path.resolve(workspacePath),
    ideSessionId,
  });
}

/**
 * Best-effort: derive a short chat title from the transcript named in the hook
 * stdin, mirroring gocode-sync's `deriveTitleFromMessages` (first user message's
 * first meaningful line). Used to name WHICH chat finished in the push body.
 * Reads at most the first ~64KB of the JSONL (titles come from the first user
 * turn). Returns undefined on any problem — never throws.
 */
export async function chatTitleFromHookStdin(
  hookStdin: string | undefined,
): Promise<string | undefined> {
  if (!hookStdin || hookStdin.trim() === "") return undefined;
  let transcriptPath: string | undefined;
  try {
    const p = JSON.parse(hookStdin) as Record<string, unknown>;
    const v = p.transcript_path ?? p.transcriptPath;
    if (typeof v === "string" && v.trim() !== "") transcriptPath = v;
  } catch {
    return undefined;
  }
  if (!transcriptPath) return undefined;
  let raw: string;
  try {
    raw = await fs.readFile(transcriptPath, "utf8");
  } catch {
    return undefined;
  }
  // Prefer the IDE's OWN assigned chat name when the transcript carries one, so
  // the push names the chat exactly as the user sees it in the sidebar (rather
  // than a synthesized first-line title). Verified empirically (2026-06-12):
  //   - Claude Code writes `{"type":"ai-title","aiTitle":"<sidebar name>"}`
  //     records, refined over the chat's life — so take the LAST one.
  //   - Cursor agent transcripts carry NO title record (only role/message), so
  //     this scan no-ops for Cursor and we fall through to synthesis below.
  // Defensive: also accept a legacy Claude `{"type":"summary","summary":"…"}`
  // record so an older/newer format degrades gracefully instead of throwing.
  {
    let assigned: string | undefined;
    for (const line of raw.split("\n")) {
      const t = line.trim();
      if (!t || (!t.includes("ai-title") && !t.includes("summary"))) continue;
      let rec: Record<string, unknown>;
      try {
        rec = JSON.parse(t) as Record<string, unknown>;
      } catch {
        continue;
      }
      const type = String(rec.type ?? "");
      let cand: unknown;
      if (type === "ai-title") cand = rec.aiTitle ?? rec.ai_title;
      else if (type === "summary") cand = rec.summary;
      if (typeof cand === "string" && cand.trim() !== "") {
        assigned = cand.trim(); // keep scanning → last assigned title wins
      }
    }
    if (assigned) {
      if (assigned.length > 80) assigned = assigned.slice(0, 79).trimEnd() + "…";
      return assigned;
    }
  }
  // Synthesis fallback (no IDE-assigned title): name the chat after the LAST
  // user prompt — the one that JUST finished — not the first prompt of the
  // conversation. This reminds the user where they left off (per 2026-06-12
  // request). We keep the last good title and return it after the full scan.
  let lastTitle: string | undefined;
  for (const line of raw.split("\n")) {
    const t = line.trim();
    if (!t) continue;
    let rec: Record<string, unknown>;
    try {
      rec = JSON.parse(t) as Record<string, unknown>;
    } catch {
      continue;
    }
    // role: top-level `role` (Cursor) or nested `message.role` / `type` (Claude).
    const nested =
      rec.message && typeof rec.message === "object"
        ? (rec.message as Record<string, unknown>)
        : undefined;
    const role = String(rec.role ?? nested?.role ?? rec.type ?? "");
    if (role !== "user" && role !== "human") continue;
    // content: string or block array, inline or nested.
    let content = "";
    const src = rec.content ?? rec.text ?? nested?.content;
    if (typeof src === "string") content = src;
    else if (Array.isArray(src)) {
      for (const b of src) {
        if (typeof b === "string") content += b + "\n";
        else if (b && typeof b === "object" && typeof (b as Record<string, unknown>).text === "string")
          content += String((b as Record<string, unknown>).text) + "\n";
      }
    }
    // Strip the harness `<user_query>` / `<timestamp>` plumbing so the title is
    // the human's words (mirrors gocode-sync's sanitizer, minimal form).
    content = content
      .replace(/<timestamp(?:\s[^>]*)?>[\s\S]*?<\/timestamp>/gi, "")
      .replace(/<image_files(?:\s[^>]*)?>[\s\S]*?<\/image_files>/gi, "")
      .replace(/<open_and_recently_viewed_files(?:\s[^>]*)?>[\s\S]*?<\/open_and_recently_viewed_files>/gi, "")
      .replace(/\[Image\](?!\()\s*/g, "")
      .replace(/<\/?user_query(?:\s[^>]*)?>/gi, "");
    const firstLine = content
      .split("\n")
      .map((l) => l.trim())
      .find((l) => l !== "");
    if (!firstLine) continue;
    let title = firstLine.replace(/^[#>\-*+\s]+/, "").replace(/[*_`]+/g, "").trim();
    if (title === "") continue;
    if (title.length > 80) title = title.slice(0, 79).trimEnd() + "…";
    lastTitle = title; // keep scanning → LAST user prompt wins
  }
  return lastTitle;
}

/**
 * Env var an Autopilot (Ralph/Homer) loop exports to mark that IT owns the
 * current turn's notification (T-N7 / PRD §3.2). When truthy, {@link onStop}
 * suppresses its per-turn ping entirely: the loop sends its OWN
 * `loop_completed`/`loop_halted` Autopilot ping (`_loop_inner.sh
 * push_notify_local`), so any stop-hook-driven `finished`/`push` ping for the
 * same turn would be a duplicate of it.
 *
 * Defensive by design: today a Ralph `claude-tmux` iteration runs `claude` in its
 * own tmux pane (Claude Code has no `Stop` hook here) and is NOT a Cursor turn, so
 * the only per-turn hook (`cursor stop`) never fires for a loop — no double-fire
 * exists to suppress. This gate is the READING half of the contract (the loop
 * script exports the marker, T-N5) so that if a future loop arrangement DOES trip
 * a stop hook, the duplicate is gated off at the source.
 */
export const AUTOPILOT_OWNS_TURN_ENV = "GOCODE_AUTOPILOT_OWNS_TURN";

/**
 * True when {@link AUTOPILOT_OWNS_TURN_ENV} is set to a truthy value. Treats the
 * usual falsy strings (`""`, `0`, `false`, `no`, `off`, any case) as not-owned so
 * an accidental empty/`0` export never silently eats every per-turn ping.
 */
export function autopilotOwnsTurn(env: NodeJS.ProcessEnv = process.env): boolean {
  const raw = env[AUTOPILOT_OWNS_TURN_ENV];
  if (raw == null) return false;
  const v = raw.trim().toLowerCase();
  return v !== "" && v !== "0" && v !== "false" && v !== "no" && v !== "off";
}

/**
 * The end-of-turn dispatcher (PRD §2.2). Resolves settings, then either delegates
 * to the auto-push flow (which sends its own notification) OR fires the plain
 * `finished` ping — NEVER both, so a turn produces exactly one notification.
 *
 * Best-effort + total: it NEVER throws and NEVER rejects — every branch returns
 * an {@link OnStopResult}, and the caller maps any result to process exit 0 so a
 * slow/failed push or send can never block the agent's turn (PRD §0.5).
 */
export async function onStop(opts: OnStopOptions = {}): Promise<OnStopResult> {
  const source = opts.source ?? "unknown";
  // Effective project root: prefer the workspace the hook stdin names (Cursor &
  // Claude run hooks from the IDE's config dir, so process.cwd() is e.g.
  // `~/.cursor` — using it makes the project show as ".cursor"). An explicit
  // --cwd flag still wins (tests / manual invocations). Falls back to cwd.
  const rawCwd = opts.cwd ?? process.cwd();
  const cwd = opts.cwd ?? workspaceRootFromHookStdin(opts.hookStdin) ?? rawCwd;
  const deriveRepo = opts.deriveRepo ?? deriveRepoIdentity;
  const resolveSettings = opts.resolveSettings ?? resolveNotifySettings;

  const logLine = async (line: string): Promise<void> => {
    try {
      if (opts.log) await opts.log(line);
      else await appendLog(`ON-STOP: ${line}`, { home: opts.home, timestamp: opts.timestamp });
    } catch {
      // logging must never be the thing that blocks the flow
    }
  };

  const sendImpl: SendFn =
    opts.sendImpl ??
    ((payload) =>
      send(payload, {
        home: opts.home,
        server: opts.server,
        fetchImpl: opts.fetchImpl,
        timeoutMs: opts.timeoutMs,
        timestamp: opts.timestamp,
      }));

  const desktopImpl: DesktopFn = opts.notifyDesktopImpl ?? notifyDesktop;

  /**
   * Fire a branded local desktop banner for this turn (PRD §3) when
   * `settings.desktop.enabled` is true. Best-effort + total: never throws, and
   * the result is purely informational (the phone push is the source of truth).
   * Gated on the SAME server-synced settings as the phone push so a toggle on
   * the app or terminal flips the computer banner too. Returns undefined when
   * desktop is disabled (so the result field is omitted).
   */
  const fireDesktop = async (
    settings: NotifySettings,
    banner: DesktopPayload,
    source?: string,
    ideChatId?: string,
  ): Promise<DesktopResult | undefined> => {
    if (settings.desktop?.enabled === false) return undefined;
    if (opts.dryRun) {
      await logLine(`dry-run: would show desktop banner "${banner.title ?? ""}"`);
      return undefined;
    }
    try {
      const res = await desktopImpl(
        {
          ...banner,
          sound: settings.desktop?.sound !== false,
          // Best-effort click target (PRD §3.6): clicking the banner opens the
          // IDE window for THIS project (the agent's cwd), the same IDE that
          // raised the turn. Omitted when we can't name the IDE or the path —
          // then the banner is display-only (graceful, never a dead click).
          click: clickTarget(source, cwd, ideChatId),
        },
        {
          home: opts.home,
          timeoutMs: opts.timeoutMs,
          timestamp: opts.timestamp,
        },
      );
      await logLine(`desktop banner → ${res.ok ? "shown" : "failed"} (${res.platform})`);
      return res;
    } catch (err) {
      // desktop banner must never block the turn — but leave a breadcrumb so a
      // throwing (injected/future) impl is diagnosable from the notify log.
      await logLine(
        `desktop banner threw — ignored: ${err instanceof Error ? err.message : String(err)}`,
      );
      return undefined;
    }
  };

  try {
    // ── Step -0.5: suppress Claude hooks imported by Cursor. ──
    // Cursor automatically loads Claude Code hooks from ~/.claude/settings.json.
    // Keep those hooks installed for the standalone Claude CLI, but when their
    // stdin carries Cursor's documented `cursor_version`, let the native Cursor
    // hook be the single owner of the turn. This replaces the stale machine-wide
    // GOCODE_NOTIFY_SKIP_RUNTIMES policy without silencing standalone Claude.
    if (isClaudeHookImportedByCursor(source, opts.hookStdin)) {
      await logLine(
        `Cursor-imported Claude hook → suppressed ${source} duplicate (native Cursor hook is authoritative)`,
      );
      return {
        mode: "embedded-claude-suppressed",
        settingsSource: "default",
        detail: "Cursor imported the Claude hook — native Cursor hook owns the turn",
      };
    }

    // ── Step 0: Autopilot-owns-turn gate (T-N7 / PRD §3.2). ──
    // When an Autopilot loop has marked that it owns this turn, it sends its OWN
    // loop_completed/loop_halted Autopilot ping, so ANY per-turn stop-hook ping
    // here (plain `finished` OR the auto-push notification) would be a duplicate.
    // Suppress entirely — no send, no git push — before doing any other work.
    // Best-effort + safe: gated behind an explicit truthy env marker only, so a
    // normal hand-driven turn (no marker) is never affected.
    if (autopilotOwnsTurn(opts.env)) {
      await logLine(
        `autopilot owns turn (${AUTOPILOT_OWNS_TURN_ENV}) → suppressed per-turn ${source} ping (loop ping is authoritative)`,
      );
      return {
        mode: "autopilot-suppressed",
        settingsSource: "default",
        detail: "autopilot loop owns the turn — per-turn ping suppressed",
      };
    }

    // ── Step 0.5: user-initiated-stop gate (2026-06-13). ──
    // When the user manually presses Stop/interrupt on Cursor, the stop hook
    // reports `status: "aborted"` — a reliable "the human stopped it on purpose"
    // signal. The user wants NO notification for that (it is not a question, and
    // not a turn they want pinged). Suppress entirely BEFORE any auto-push OR
    // plain-send work, so a manual interrupt never fires a push/commit either.
    // Only Cursor's `aborted` qualifies (the one runtime with a reliable manual-
    // stop discriminator); Claude/OpenCode have no such signal and keep their
    // `finished` fallback. Real questions are unaffected on every runtime.
    const earlyHookStatus = parseCursorStopStatus(opts.hookStdin);
    if (shouldSuppressAbortedStop(source, earlyHookStatus)) {
      await logLine(
        `user-initiated stop (${source} aborted) → suppressed per-turn ping (not a question; manual interrupt)`,
      );
      return {
        mode: "aborted-suppressed",
        settingsSource: "default",
        detail: "user pressed Stop/interrupt — per-turn ping suppressed",
      };
    }

    // ── Step 1: derive repo identity (never throws — local fallback on failure). ──
    let repo: RepoIdentity | undefined;
    try {
      repo = await deriveRepo(cwd);
    } catch {
      repo = undefined; // resolution falls back to the global blob
    }

    // ── Step 2: resolve merged settings for this repo (fail-safe: auto-push OFF). ──
    const resolved = await resolveSettings({
      home: opts.home,
      repo,
      server: opts.server,
      fetchImpl: opts.fetchImpl,
      timeoutMs: opts.timeoutMs,
      ttlMs: opts.ttlMs,
      now: opts.now,
    });
    const settings = resolved.settings;
    const autoPushOn = settings.auto_push?.enabled === true;

    // ── Step 3a: auto-push owns the notification for this turn. ──
    if (autoPushOn) {
      const pushImpl = opts.pushImpl ?? pushOnStop;
      const push = await pushImpl({
        settings: toPushSettings(settings),
        source,
        cwd,
        project: projectLabel(repo, cwd),
        dedupeKey: opts.dedupeKey,
        dryRun: opts.dryRun,
        server: opts.server,
        fetchImpl: opts.fetchImpl,
        timeoutMs: opts.timeoutMs,
        timestamp: opts.timestamp,
        home: opts.home,
      });
      await logLine(`auto-push path → ${push.outcome} (source: ${source}, settings: ${resolved.source})`);
      // A push flow owns the turn only if it actually emitted a notification.
      // `clean-tree` and other no-op/failure outcomes can return notified!==true;
      // in that case send the normal completion/error fallback so enabling
      // auto-push never makes an otherwise valid end-of-turn notification vanish.
      if (push.notified !== true && !opts.dryRun) {
        const fallbackKind: NotifyKind =
          push.outcome === "commit-failed" || push.outcome === "push-rejected" ||
          push.outcome === "conflict-aborted"
            ? "error"
            : cursorStopStatusToKind(earlyHookStatus);
        const fallbackPayload: SendPayload = { kind: fallbackKind, source };
        const fallbackProject = projectLabel(repo, cwd);
        if (fallbackProject) fallbackPayload.project = fallbackProject;
        if (opts.dedupeKey) fallbackPayload.dedupe_key = opts.dedupeKey;
        const ideChatId = ideChatIdFromHookStdin(source, cwd, opts.hookStdin);
        if (ideChatId) fallbackPayload.ide_chat_id = ideChatId;
        const chatTitle = await chatTitleFromHookStdin(opts.hookStdin);
        if (chatTitle) fallbackPayload.chat = chatTitle;

        const fallbackBody =
          fallbackKind === "error" && push.detail
            ? push.detail
            : undefined;
        if (fallbackBody) fallbackPayload.body = fallbackBody;
        const desktopBanner: DesktopPayload = {
          title: decorateTitle({
            kind: fallbackKind,
            source,
            project: fallbackProject,
          }),
          body: decorateBody({
            kind: fallbackKind,
            body: fallbackBody,
            project: fallbackProject,
            chat: chatTitle,
          }),
          kind: fallbackKind,
        };
        const [sent, desktop] = await Promise.all([
          sendImpl(fallbackPayload),
          fireDesktop(settings, desktopBanner, source, ideChatId),
        ]);
        await logLine(
          `auto-push ${push.outcome} produced no notification → ${fallbackKind} fallback ${
            sent.ok ? "delivered" : "failed"
          }`,
        );
        return {
          mode: "send",
          settingsSource: resolved.source,
          push,
          send: sent,
          desktop,
          repo,
          detail: push.detail,
        };
      }

      // Branded desktop banner mirroring the push notification (PRD §3).
      let desktop: DesktopResult | undefined;
      if (push.notified === true) {
        const project = projectLabel(repo, cwd);
        const isError = push.outcome === "conflict-aborted" || push.outcome === "push-rejected";
        const pushKind: NotifyKind = isError ? "error" : "finished";
        // Decorate WORD-FOR-WORD like the phone push (PRD §3): the auto-push
        // path leaves `title` to the server default per kind, and folds the
        // project into title + body exactly as `dispatcher._decorated_*` does.
        const rawBody =
          push.detail || (isError ? "Auto-push needs you" : `Pushed to ${push.branch ?? "branch"}`);
        desktop = await fireDesktop(
          settings,
          {
            title: decorateTitle({ kind: pushKind, source, project }),
            body: decorateBody({ kind: pushKind, body: rawBody, project }),
            kind: pushKind,
          },
          source,
        );
      }
      return { mode: "push", settingsSource: resolved.source, push, desktop, repo, detail: push.detail };
    }

    // ── Step 3b: auto-push off → the plain notification (legacy flow). ──
    // Derive the notification kind from the Cursor stop hook's stdin JSON (T-CUR1
    // / PRD §8.5; aborted handling 2026-06-13). The status maps:
    //   completed  → finished          (agent turned cleanly)
    //   aborted    → (SUPPRESSED upstream at Step 0.5 for Cursor; finished fallback)
    //   error      → error             (agent hit an error)
    //   absent     → finished          (back-compat: no stdin or unrecognised status)
    // Reuse the status already parsed at Step 0.5 (single parse per turn).
    const hookStatus = earlyHookStatus;
    const sendKind = cursorStopStatusToKind(hookStatus);

    if (opts.dryRun) {
      await logLine(`dry-run: would send ${sendKind} (auto-push off, source: ${source}, settings: ${resolved.source})`);
      return { mode: "dry-run-send", settingsSource: resolved.source, repo };
    }

    // Client fast-path cross-source dedup (T-N2 / PRD §2.2): before the plain
    // send, consult a short-TTL lock keyed by repo+kind+minute-bucket.
    // If another source (e.g. the Cursor `stop` hook vs this Claude `Stop` hook)
    // already claimed the bucket within the window, skip OUR local send — the
    // first arrival's notification stands. Best-effort + fail-open: the check
    // never throws, and on any doubt it returns "send" (the server is the
    // authoritative coalescer — guardrail §3). Scoped to the plain-send path so
    // the auto-push git flow above is never skipped.
    const dedupCheck = opts.dedupCheck ?? checkDedupLock;
    let decision: DedupDecision = "send";
    try {
      decision = await dedupCheck({
        repoKey: repo?.repo_key,
        kind: sendKind,
        source,
        windowMs: opts.dedupWindowMs,
        home: opts.home,
      });
    } catch {
      decision = "send"; // defence in depth — never let dedup block the send
    }
    if (decision === "suppress") {
      await logLine(`dedup fast-path → suppressed duplicate ${sendKind} (source: ${source}, settings: ${resolved.source})`);
      return { mode: "deduped", settingsSource: resolved.source, repo };
    }

    const payload: SendPayload = { kind: sendKind, source };
    const project = projectLabel(repo, cwd);
    if (project) payload.project = project;
    if (opts.dedupeKey) payload.dedupe_key = opts.dedupeKey;
    // Deep-link target: the synced chat's id (so tapping the push opens the
    // chat, not just Home). Best-effort — omitted when the hook payload has no
    // stable session id (push then falls back to Home, as before).
    const ideChatId = ideChatIdFromHookStdin(source, cwd, opts.hookStdin);
    if (ideChatId) payload.ide_chat_id = ideChatId;
    // Name WHICH chat finished in the body (best-effort; omitted if unreadable).
    const chatTitle = await chatTitleFromHookStdin(opts.hookStdin);
    if (chatTitle) payload.chat = chatTitle;
    // Fire the phone push and the branded desktop banner in parallel (PRD §3):
    // the computer gets told the same instant the phone does, and a slow banner
    // never delays the phone send. The banner reuses the SAME project label,
    // kind, and (when present) chat title that the phone notification carries.
    // Decorate the banner WORD-FOR-WORD like the phone push (PRD §3): same
    // emoji + source label + project folded into the title, and the per-kind
    // default body with project (+ chat title) folded in — exactly what the
    // server's `_decorated_title`/`_decorated_body` produce for this push. The
    // CLI omits an explicit title (like the phone send) so the per-kind default
    // ("Agent finished" / …) flows through identically on both surfaces.
    const desktopBanner: DesktopPayload = {
      title: decorateTitle({ kind: sendKind, source, project }),
      body: decorateBody({ kind: sendKind, project, chat: chatTitle }),
      kind: sendKind,
    };
    const [sent, desktop] = await Promise.all([
      sendImpl(payload),
      fireDesktop(settings, desktopBanner, source, ideChatId),
    ]);
    await logLine(`send path → ${sendKind} ${sent.ok ? "delivered" : "failed"} (source: ${source}, settings: ${resolved.source})`);
    return { mode: "send", settingsSource: resolved.source, send: sent, desktop, repo };
  } catch (err) {
    // Defence in depth: the dispatcher must never throw. Degrade to a logged
    // no-op so the hook's turn is never blocked (PRD §0.5).
    await logLine(`unexpected error — treated as no-op: ${err instanceof Error ? err.message : String(err)}`);
    return { mode: "send", settingsSource: "default", detail: "unexpected error" };
  }
}
