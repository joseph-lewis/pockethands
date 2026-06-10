// Transcript content sanitizer (2026-06-10).
//
// THE PROBLEM: Cursor (and to a lesser extent Claude Code) wrap the real user
// prompt in machine-oriented XML-ish envelope tags before handing it to the
// model — e.g. `<user_query>…</user_query>`, a `<timestamp>…</timestamp>` line,
// an `[Image] <image_files>… These images can be copied …</image_files>` block,
// plus harness context blocks like `<open_and_recently_viewed_files>` and
// `<agent_transcripts>`. These are NOT part of what the human typed; they're
// plumbing. When we sync the transcript to the phone verbatim they render as
// ugly raw tags (see the user's screenshots). This module strips that plumbing
// so the synced chat reads like the human conversation it actually is.
//
// DESIGN PRINCIPLES
//  - Conservative: only strip envelopes we KNOW are harness plumbing. Never
//    touch fenced code blocks (``` … ```) — a real chat about XML/HTML must keep
//    its angle brackets. We mask code fences out, sanitize, then restore them.
//  - Unwrap vs drop: `<user_query>` is UNWRAPPED (keep the human's words);
//    `<timestamp>`, `<image_files>`, and the big context blocks are DROPPED
//    (pure plumbing the human never wrote).
//  - Idempotent + total: running twice is a no-op; an all-plumbing message
//    collapses to "" (the caller drops empty messages, as it already does).
//  - Zero runtime deps — pure string work.

/** Tag names whose ENTIRE block (open→close, inclusive) is dropped. These are
 *  harness context the human never authored. */
const DROP_BLOCK_TAGS = [
  "timestamp",
  "image_files",
  "open_and_recently_viewed_files",
  "agent_transcripts",
  "additional_data",
  "attached_files",
  "current_file",
  "linter_errors",
  "manually_added_selection",
];

/** Tag names that are UNWRAPPED — the inner text is the human's real prompt, so
 *  we keep the inner content and just remove the surrounding tags. */
const UNWRAP_TAGS = ["user_query", "user_message", "additional_system_message"];

/** Build a case-insensitive, dot-all regex for `<tag …>…</tag>` (whole block). */
function dropBlockRe(tag: string): RegExp {
  // [\s\S]*? = non-greedy across newlines. Allow optional attributes on the open tag.
  return new RegExp(`<${tag}(?:\\s[^>]*)?>[\\s\\S]*?<\\/${tag}>`, "gi");
}

/** Build a regex matching just the open OR close tag of `tag` (for unwrap). */
function tagBoundaryRe(tag: string): RegExp {
  return new RegExp(`<\\/?${tag}(?:\\s[^>]*)?>`, "gi");
}

/**
 * Mask fenced code blocks so sanitization never edits inside them, then return
 * a restore function. Triple-backtick fences only (the common case in chats).
 */
function maskCodeFences(text: string): { masked: string; restore: (s: string) => string } {
  const blocks: string[] = [];
  const masked = text.replace(/```[\s\S]*?```/g, (m) => {
    const token = `\u0000FENCE${blocks.length}\u0000`;
    blocks.push(m);
    return token;
  });
  const restore = (s: string): string =>
    s.replace(/\u0000FENCE(\d+)\u0000/g, (_m, i) => blocks[Number(i)] ?? "");
  return { masked, restore };
}

/**
 * Sanitize ONE message's content: strip Cursor/Claude harness envelope tags,
 * unwrap the real user query, and drop image/context plumbing. Returns the
 * cleaned text (may be "" if the message was entirely plumbing).
 */
export function sanitizeContent(input: string): string {
  if (!input || typeof input !== "string") return "";
  // Never edit inside code fences.
  const { masked, restore } = maskCodeFences(input);
  let out = masked;

  // 1) Drop whole plumbing blocks (timestamp, image_files, context dumps, …).
  for (const tag of DROP_BLOCK_TAGS) {
    out = out.replace(dropBlockRe(tag), "");
  }

  // 2) Drop the "[Image]" marker Cursor prepends before an image block (the
  //    block itself is already gone from step 1; this removes the orphan, both
  //    when it sat on its own line and when it was inline before the block).
  //    Negative lookahead for "(" so a real markdown image link "[Image](url)"
  //    is left untouched.
  out = out.replace(/\[Image\](?!\()\s*/g, "");

  // 3) Unwrap the real human prompt(s): remove just the boundary tags.
  for (const tag of UNWRAP_TAGS) {
    out = out.replace(tagBoundaryRe(tag), "");
  }

  // 4) Collapse the whitespace the removals left behind: 3+ newlines → 2, and
  //    trim leading/trailing whitespace. (Done on masked text so fence tokens,
  //    which contain no newlines, are unaffected.)
  out = out.replace(/\n{3,}/g, "\n\n").replace(/[ \t]+\n/g, "\n").trim();

  return restore(out);
}

/**
 * Derive a short, human-readable chat title from already-sanitized messages.
 * Uses the first user message's first non-empty line (the gist of what they
 * asked), stripped of markdown noise and clipped to `maxLen`. Returns undefined
 * when there's nothing usable (caller falls back to "<IDE> · <project>").
 */
export function deriveTitleFromMessages(
  messages: Array<{ role: string; content: string }>,
  maxLen = 80,
): string | undefined {
  const firstUser = messages.find((m) => m.role === "user" && m.content.trim() !== "");
  if (!firstUser) return undefined;
  // First non-empty line, minus leading markdown bullets/heading marks/quotes.
  let line =
    firstUser.content
      .split("\n")
      .map((l) => l.trim())
      .find((l) => l !== "") ?? "";
  line = line
    .replace(/^[#>\-*+\s]+/, "") // strip leading heading/bullet/quote marks
    .replace(/[*_`]+/g, "") // strip inline markdown emphasis/code ticks
    .replace(/\u200b/g, "") // strip our zero-width tool sentinel
    .trim();
  if (line === "") return undefined;
  if (line.length > maxLen) line = line.slice(0, maxLen - 1).trimEnd() + "…";
  return line;
}
