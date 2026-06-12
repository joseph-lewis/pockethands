// Cursor capture adapter (PRD "Per-IDE capture adapters").
//
// SAFETY + STABILITY: Cursor persists chat history in private, undocumented
// SQLite blobs that change shape between releases. The PRD is explicit: PREFER
// the id/transcript the hook is HANDED over reverse-engineering the private
// store. So this adapter consumes the Cursor `stop` hook's stdin payload (which
// Cursor provides to hooks) and extracts the current conversation from it. We do
// NOT open Cursor's SQLite or walk its storage — that would be both brittle and
// the exact "read everything" behaviour the PRD forbids.
//
// CURSOR 3.x CHANGE (fixed 2026-06-10): newer Cursor releases STOPPED putting the
// conversation inline in the stop-hook payload. Instead they hand a
// `transcript_path` pointing at a per-conversation JSONL file (same shape Claude
// Code uses: one record per line, `{ role, message: { content: [...] } }`). The
// old adapter only looked for an inline `messages` array, so on Cursor 3.x it
// always returned null → "nothing to sync" (the "where are my chats?"
// regression; sync.log shows the cutover at 2026-06-07 ~02:22Z). We now read the
// JSONL when there's no inline conversation, mirroring capture/claude.ts.
//
// If neither an inline conversation NOR a readable transcript file is present we
// return null → nothing is synced for that turn (fail-safe, never throw).
//
// Zero runtime deps — Node built-ins only.
import { promises as fs } from "node:fs";
import path from "node:path";
import {
  normaliseRole,
  type CapturedTranscript,
  type TranscriptMessage,
} from "../transcript.js";
import { sanitizeContent, deriveTitleFromMessages } from "../sanitize.js";
import { deriveRepoIdentity, deriveBranch } from "../repo_key.js";

/** The (best-effort) shape of Cursor's stop-hook stdin payload we consume. */
export interface CursorHookPayload {
  /** Stable per-conversation id Cursor assigns. */
  conversation_id?: string;
  conversationId?: string;
  /** Cursor 3.x: path to a JSONL transcript file for THIS conversation. */
  transcript_path?: string;
  transcriptPath?: string;
  /** Workspace root. */
  workspace_path?: string;
  workspaceRoots?: string[];
  /**
   * Cursor's REAL stop-hook field (per cursor.com/docs/hooks): the workspace
   * root list is delivered as snake_case `workspace_roots`, NOT camelCase
   * `workspaceRoots` nor `workspace_path`. Missing this meant we fell through to
   * `process.cwd()` (= ~/.cursor when Cursor runs the hook from its config dir),
   * so the synced chat's workspace/repo_label became ".cursor" AND the deep-link
   * external_chat_id (which hashes the workspace) was wrong → "Chat not found"
   * on tap. Read it first. (2026-06-12 fix; mirrors @trygocode/notify.)
   */
  workspace_roots?: string[];
  cwd?: string;
  /** Optional conversation title. */
  title?: string;
  /** Messages, under one of several keys Cursor has used (pre-3.x inline). */
  messages?: unknown;
  conversation?: unknown;
  transcript?: unknown;
}

function firstString(...vals: Array<unknown>): string | undefined {
  for (const v of vals) {
    if (typeof v === "string" && v.trim() !== "") return v;
  }
  return undefined;
}

/**
 * Derive git_provider from a normalized remote host. Conservative: null when
 * not github.com or gitlab.com.
 */
function gitProviderFromNormalized(normalized: string): "github" | "gitlab" | null {
  if (!normalized) return null;
  const host = normalized.split("/")[0];
  if (host === "github.com") return "github";
  if (host === "gitlab.com") return "gitlab";
  // Self-hosted gitlab (any <host>.gitlab.com or explicit gitlab host)
  if (host.endsWith(".gitlab.com")) return "gitlab";
  return null;
}

// ── Loop-origin suppression (2026-06-10) ───────────────────────────────────────
// Ralph / Homer / Autopilot loop iterations drive an agent with a distinctive
// loop-body prompt that instructs the agent to emit sentinel markers
// (RALPH_ALL_DONE, RALPH_ITER_OK, HOMER_QUESTION, …). A human-driven chat never
// contains these. The user's explicit ask: loop iterations must NOT become synced
// chats — only their lifecycle NOTIFICATIONS (Complete/Halt/Question/Blocker)
// should surface (handled separately by gocode-notify's Autopilot badge). So if a
// captured transcript is clearly a loop iteration, we drop it from sync.
//
// Accurate-by-construction: these markers are injected by the loop runner itself,
// so matching them cannot suppress a normal chat (no false positives). Override
// with GOCODE_SYNC_NO_LOOP_SUPPRESS=1 if ever needed.
const LOOP_SENTINELS: RegExp =
  /\b(?:RALPH|HOMER)_(?:ALL_DONE|ITER_OK|ITER_FAIL|QUESTION|WRONG_BRANCH|BLOCKED|WAITING)\b/;

function isLoopOriginTranscript(messages: TranscriptMessage[]): boolean {
  if (process.env.GOCODE_SYNC_NO_LOOP_SUPPRESS === "1") return false;
  // The loop body is injected as a user turn every iteration, so scanning user
  // messages is sufficient and cheap. Check the first few to bound cost.
  let scanned = 0;
  for (const m of messages) {
    if (m.role !== "user") continue;
    if (LOOP_SENTINELS.test(m.content)) return true;
    if (++scanned >= 6) break;
  }
  return false;
}

/** Pull verbatim text out of a `content` field (string or block array). Handles
 * both Cursor's and Claude's block shapes: {type:"text",text}, tool_use,
 * tool_result, or a bare string. */
function extractContent(content: unknown): string {
  if (typeof content === "string") return content;
  if (Array.isArray(content)) {
    const parts: string[] = [];
    for (const block of content) {
      if (typeof block === "string") {
        parts.push(block);
      } else if (block && typeof block === "object") {
        const b = block as Record<string, unknown>;
        if (typeof b.text === "string") parts.push(b.text);
        else if (b.type === "tool_use" && typeof b.name === "string")
          parts.push(`\u200b[tool: ${b.name}]`);
        else if (b.type === "tool_result") parts.push("\u200b[tool result]");
      }
    }
    return parts.join("\n").trim();
  }
  return "";
}

/** Coerce one raw message-ish object into a {@link TranscriptMessage}. Handles
 * BOTH the legacy inline shape (pre-3.x: `content`/`text` directly) and the
 * Cursor 3.x JSONL record shape (`{ role, message: { content: [...] } }`). */
function coerceMessage(raw: unknown): TranscriptMessage | null {
  if (!raw || typeof raw !== "object") return null;
  const r = raw as Record<string, unknown>;
  const nested = (r.message && typeof r.message === "object"
    ? (r.message as Record<string, unknown>)
    : undefined);
  // role: top-level `role`/`type` (Cursor JSONL uses top-level `role`; Claude
  // JSONL uses top-level `type` + nested `message.role`).
  const roleSrc = r.role ?? r.type ?? nested?.role;
  // content: inline (`content`/`text`) OR nested under `message.content`.
  let content = "";
  if (typeof r.content === "string") content = r.content;
  else if (typeof r.text === "string") content = r.text;
  else if (Array.isArray(r.content)) content = extractContent(r.content);
  else if (nested) content = extractContent(nested.content);
  if (!content) return null;
  // Strip Cursor's harness envelope plumbing (<timestamp>/<user_query>/
  // <image_files>/context dumps) so the synced chat reads like the real
  // conversation. An all-plumbing message collapses to "" → dropped.
  content = sanitizeContent(content);
  if (!content) return null;
  const msg: TranscriptMessage = { role: normaliseRole(roleSrc), content };
  if (typeof r.timestamp === "string") msg.ts = r.timestamp;
  return msg;
}

/** Pull a messages array out of the payload under any of the keys Cursor uses
 * for the LEGACY inline shape (pre-3.x). Returns [] when none present. */
function extractInlineMessages(payload: CursorHookPayload): TranscriptMessage[] {
  const candidates: unknown[] = [];
  for (const key of ["messages", "conversation", "transcript"] as const) {
    const v = payload[key];
    if (Array.isArray(v)) candidates.push(...v);
    else if (v && typeof v === "object" && Array.isArray((v as Record<string, unknown>).messages)) {
      candidates.push(...((v as Record<string, unknown>).messages as unknown[]));
    }
  }
  const out: TranscriptMessage[] = [];
  for (const c of candidates) {
    const m = coerceMessage(c);
    if (m) out.push(m);
  }
  return out;
}

/** Read + parse a Cursor 3.x transcript JSONL file into messages. Returns [] on
 * any read/parse problem (fail-safe, never throws). One record per line. */
async function readTranscriptFile(transcriptPath: string): Promise<TranscriptMessage[]> {
  let raw: string;
  try {
    raw = await fs.readFile(transcriptPath, "utf8");
  } catch {
    return []; // missing/unreadable → nothing to sync, stay silent + safe
  }
  const out: TranscriptMessage[] = [];
  for (const line of raw.split("\n")) {
    const trimmed = line.trim();
    if (!trimmed) continue;
    let rec: unknown;
    try {
      rec = JSON.parse(trimmed);
    } catch {
      continue; // skip unparseable lines, never throw
    }
    const m = coerceMessage(rec);
    if (m) out.push(m);
  }
  return out;
}

/** Derive a stable session id from a transcript path when the payload omits an
 * explicit conversation id. Cursor names the file `<conversation-id>.jsonl`. */
function sessionIdFromTranscriptPath(transcriptPath: string | undefined): string | undefined {
  if (!transcriptPath) return undefined;
  const base = path.basename(transcriptPath);
  const noExt = base.replace(/\.jsonl$/i, "");
  return noExt || undefined;
}

/**
 * Capture the CURRENT Cursor conversation from the stop-hook payload. Returns
 * null when the payload carries no recognisable conversation (fail-safe).
 * `fallbackCwd` is used for the workspace path when the payload omits it.
 *
 * Async because Cursor 3.x delivers the conversation as a `transcript_path`
 * pointing at a JSONL file we must read (the legacy inline path needs no I/O).
 * The dispatcher already `await`s this.
 */
export async function captureCursor(
  payload: CursorHookPayload,
  fallbackCwd: string = process.cwd(),
): Promise<CapturedTranscript | null> {
  const transcriptPath = firstString(payload.transcript_path, payload.transcriptPath);
  const sessionId =
    firstString(payload.conversation_id, payload.conversationId) ??
    sessionIdFromTranscriptPath(transcriptPath);
  if (!sessionId) return null; // no stable id → cannot key a stable chat, skip

  // Prefer an inline conversation (pre-3.x); else read the JSONL transcript (3.x).
  let messages = extractInlineMessages(payload);
  if (messages.length === 0 && transcriptPath) {
    messages = await readTranscriptFile(transcriptPath);
  }
  if (messages.length === 0) return null;

  // Drop Ralph/Homer/Autopilot loop iterations — they must not become chats.
  if (isLoopOriginTranscript(messages)) return null;

  const workspace = firstString(
    payload.workspace_path,
    // Cursor's REAL field is snake_case `workspace_roots` (see type doc above).
    // Read both spellings so we work across Cursor versions; `workspace_roots`
    // is what current Cursor actually sends.
    payload.workspace_roots?.[0],
    payload.workspaceRoots?.[0],
    payload.cwd,
    fallbackCwd,
  )!;

  // Title: prefer the IDE-provided title; else derive a human-readable one from
  // the first (sanitized) user message so the phone never shows a bare
  // "IDE chat". Final "<IDE> · <project>" fallback lives in the app UI.
  const title = firstString(payload.title) ?? deriveTitleFromMessages(messages);

  // Git fields: best-effort repo identity + branch (PRD §2.1, §2.2).
  const resolvedWorkspace = path.resolve(workspace);
  const gitIdentity = await deriveRepoIdentity(resolvedWorkspace);
  const branch = await deriveBranch(resolvedWorkspace);
  const gitProvider = gitProviderFromNormalized(gitIdentity.normalized);

  return {
    source: "cursor",
    ide_session_id: sessionId,
    workspace_path: resolvedWorkspace,
    title,
    messages,
    repo_key: gitIdentity.repo_key,
    repo_label: gitIdentity.repo_label,
    git_provider: gitProvider,
    branch,
    synced: gitIdentity.synced,
  };
}
