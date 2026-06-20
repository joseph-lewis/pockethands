// `notify_copy` — the ONE place the desktop banner's wording is built so it
// reads WORD-FOR-WORD identical to the phone push (GOCODE_NOTIFY_DESKTOP PRD
// §3 "same title/body as the phone"). This is a faithful port of the server's
// decoration (`dispatcher._decorated_title` / `_decorated_body` +
// `notify_routes._DEFAULT_TITLES` / `_DEFAULT_BODIES`) AND the Flutter client's
// `decorateNotificationTitle` / `sourceLabelFor` (`push_notification_service.dart`
// / `firebase_push_notification_service.dart`). All three MUST agree — there is a
// cross-check test (`notify_copy.test.ts`) that pins these tables against the
// server/Flutter strings so a future edit on one side can't silently drift.
//
// Why mirror server-side copy in the CLI at all? The desktop banner fires
// LOCALLY (it never round-trips the server — that would add latency + a failure
// mode to a best-effort banner), so the CLI must reproduce the exact string the
// server would have rendered for the phone. Keeping it in its own tiny module
// (rather than inline in `on_stop.ts`) makes the "single source of truth, pinned
// by a test" contract explicit.
//
// Zero runtime deps — pure string logic, no imports.

import type { NotifyKind } from "./send.js";

/**
 * Max display length for a project / chat name folded into the title or body.
 * Mirrors the server's `_NOTIFICATION_NAME_MAX_LEN` and the Flutter client's
 * `kNotificationNameMaxLen` so a long name truncates to the SAME string the
 * phone shows.
 */
export const NOTIFICATION_NAME_MAX_LEN = 40;

/**
 * Per-kind status emoji prefixed onto the decorated title. Mirrors the server's
 * `_STATUS_EMOJI` and the Flutter client's `_statusEmojiFor`. Unknown kinds get
 * no emoji (fall through), exactly like the server.
 */
const STATUS_EMOJI: Record<string, string> = {
  finished: "✅",
  loop_completed: "✅",
  error: "❌",
  awaiting_input: "❓",
  ralph_waiting: "❓",
  loop_halted: "⚠️",
};

/**
 * Per-kind DEFAULT title used when the caller supplies no explicit title — the
 * funnel/stop-hook path always omits a title, so this is what the phone shows.
 * Mirrors the server's `notify_routes._DEFAULT_TITLES` (chat kinds) +
 * `dispatcher.LOOP_KIND_COPY` (loop kinds) EXACTLY. Keep these strings in sync
 * with the server — the cross-check test pins them.
 */
export const DEFAULT_TITLES: Record<string, string> = {
  finished: "Agent finished",
  error: "Agent hit an error",
  awaiting_input: "Agent needs you",
  loop_completed: "Autopilot finished",
  loop_halted: "Autopilot halted — needs you",
};

/**
 * Per-kind DEFAULT body used when the caller supplies no explicit body. Mirrors
 * the server's `notify_routes._DEFAULT_BODIES` + `dispatcher.LOOP_KIND_COPY`.
 */
export const DEFAULT_BODIES: Record<string, string> = {
  finished: "Your coding run finished — tap to review.",
  error: "Your coding run hit an error — tap to see what happened.",
  awaiting_input: "Your coding run is waiting on you — tap to respond.",
  loop_completed: "Your Autopilot loop finished — tap to review.",
  loop_halted: "Your Autopilot loop stopped and needs your input — tap to resolve.",
};

/** Loop kinds whose decorated title carries the "Autopilot" prefix (no project). */
const AUTOPILOT_KINDS = new Set<string>(["loop_completed", "loop_halted", "ralph_waiting"]);

/**
 * Human-readable source label for the title prefix. `"cursor"` → `"Cursor"`,
 * `"claude_code"`/`"claude"` → `"Claude"`. Mirrors the Flutter client's
 * `sourceLabelFor` and the server's `_source_label` EXACTLY: a known token maps
 * to its brand; `"manual"`/`"app"`/`"cli"` return null (no prefix); any other
 * token is title-cased defensively. Returns null when there is no label.
 */
export function sourceLabelFor(source: string | undefined): string | undefined {
  if (source == null) return undefined;
  const s = source.trim().toLowerCase();
  if (s === "") return undefined;
  switch (s) {
    case "gocode":
      return "GoCode";
    case "cursor":
      return "Cursor";
    case "claude_code":
    case "claude":
      return "Claude";
    case "opencode":
      return "OpenCode";
    case "ralph":
      return "Ralph";
    case "homer":
      return "Homer";
    // In-app origins carry no brand prefix (mirror Flutter/`_source_label`).
    case "manual":
    case "app":
    case "cli":
      return undefined;
    default: {
      // Title-case an unknown token so a new server source still renders
      // something sensible (mirrors Flutter's defensive default + the server).
      const t = source.trim();
      return t.charAt(0).toUpperCase() + t.slice(1);
    }
  }
}

/**
 * Trim + cap a project / chat name at {@link NOTIFICATION_NAME_MAX_LEN},
 * appending an ellipsis when truncated. Returns undefined when the name is
 * empty/whitespace so a blank field never folds an empty segment into the
 * title/body. Mirrors the server's `_truncate_notification_name` and the
 * client's `truncateNotificationName`.
 */
export function truncateNotificationName(name: string | undefined): string | undefined {
  if (name == null) return undefined;
  const n = name.trim();
  if (n === "") return undefined;
  if (n.length <= NOTIFICATION_NAME_MAX_LEN) return n;
  // Reserve one char for the ellipsis so the result length equals the cap.
  return n.slice(0, NOTIFICATION_NAME_MAX_LEN - 1) + "…";
}

/** Inputs to {@link decorateTitle} — mirror the server's `_decorated_title` args. */
export interface DecorateTitleInput {
  kind: NotifyKind | string;
  /** Raw title; when omitted/blank the per-kind {@link DEFAULT_TITLES} is used. */
  title?: string;
  source?: string;
  project?: string;
}

/**
 * Build the OS-rendered banner title — WORD-FOR-WORD identical to the phone push.
 * Format: `<emoji> <source label> · <project> · Autopilot — <title>`, omitting
 * any empty segment. A faithful port of the server's `_decorated_title` and the
 * Flutter client's `decorateNotificationTitle` (the project segment is suppressed
 * for autopilot/loop kinds, exactly like both). Idempotent on the emoji.
 */
export function decorateTitle(input: DecorateTitleInput): string {
  const kind = input.kind;
  const autopilot = AUTOPILOT_KINDS.has(kind);
  const rawTitle =
    input.title != null && input.title.trim() !== ""
      ? input.title
      : DEFAULT_TITLES[kind] ?? "";
  const emoji = STATUS_EMOJI[kind];
  const label = sourceLabelFor(input.source);
  // Project is folded into the title for IDE/funnel pushes, but NOT for
  // autopilot pushes (whose title already reads "<tool> · Autopilot — …").
  const projectLabel = autopilot ? undefined : truncateNotificationName(input.project);

  const prefixParts: string[] = [];
  if (label) prefixParts.push(label);
  if (projectLabel) prefixParts.push(projectLabel);
  if (autopilot) prefixParts.push("Autopilot");
  const prefix = prefixParts.join(" · ");

  // Defend against a caller that already prepended the emoji to the raw title.
  let base = rawTitle.replace(/^\s+/, "");
  if (emoji && base.startsWith(emoji)) {
    base = base.slice(emoji.length).replace(/^\s+/, "");
  }

  const emojiS = emoji ?? "";
  if (prefix) {
    const left = `${emojiS} ${prefix}`.trim();
    if (base === "") return left;
    return `${left} — ${base}`;
  }
  // No source/autopilot prefix.
  if (base === "") return emojiS;
  return emojiS ? `${emojiS} ${base}`.trim() : base;
}

/** Inputs to {@link decorateBody} — mirror the server's `_decorated_body` args. */
export interface DecorateBodyInput {
  kind: NotifyKind | string;
  /** Raw body; when omitted/blank the per-kind {@link DEFAULT_BODIES} is used. */
  body?: string;
  project?: string;
  chat?: string;
}

/**
 * Build the OS-rendered banner body — matching the phone push. Folds the project
 * (+ optional chat title) into the body: `<project> · <body>` or
 * `<project> › <chat> · <body>`. A faithful port of the server's `_decorated_body`
 * and the client's `decorateNotificationBody`. When no body is supplied the
 * per-kind {@link DEFAULT_BODIES} is used so the banner is never body-less (the
 * phone is never title-only either).
 */
export function decorateBody(input: DecorateBodyInput): string {
  const raw =
    input.body != null && input.body.trim() !== ""
      ? input.body
      : DEFAULT_BODIES[input.kind] ?? "";
  const base = raw.trim() !== "" ? raw.trim() : undefined;
  const proj = truncateNotificationName(input.project);
  const conv = truncateNotificationName(input.chat);
  const contextParts = [proj, conv].filter((p): p is string => p != null);
  if (contextParts.length === 0) return base ?? "";
  const context = contextParts.join(" › ");
  if (base == null) return context;
  return `${context} · ${base}`;
}
