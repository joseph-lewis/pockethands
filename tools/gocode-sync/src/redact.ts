// Size-cap + best-effort secret redaction (PRD "Hard safety constraints" §6).
//
// Before ANY transcript leaves the machine we (a) run a best-effort redaction
// pass over each message's content to mask obvious secrets, and (b) cap the
// total payload size so a runaway transcript can never balloon the upload. Both
// are conservative: redaction never changes message structure, and the cap
// truncates oldest-first while always keeping the most recent messages (the
// part the user actually wants to read on their phone).
//
// This is best-effort, NOT a security guarantee — the README is explicit that
// transcripts may contain code/secrets and that this is why the feature is
// off-by-default + opt-in. Redaction reduces accidental leakage; it does not
// promise to catch everything.
//
// Zero runtime deps — Node built-ins only.
import type { CapturedTranscript, TranscriptMessage } from "./transcript.js";

/** Default max serialized payload size (bytes) before truncation kicks in. */
export const DEFAULT_MAX_BYTES = 512 * 1024; // 512 KiB

/** Placeholder substituted for a matched secret. */
const MASK = "«redacted»";

/**
 * Patterns we mask. Conservative on purpose — each targets a high-confidence
 * secret shape so we don't shred ordinary prose/code. Order matters only for
 * readability; all are applied.
 */
/**
 * Single-token secret patterns: the ENTIRE match is the secret and is replaced
 * wholesale by {@link MASK}. No capture groups are consulted (relying on
 * `String.prototype.replace` callback positional args is fragile — the offset
 * and full-string args sit right after the capture groups and have previously
 * been misread as a "group", leaking the token). We mask the whole match here,
 * so there is nothing to get wrong.
 */
const TOKEN_PATTERNS: ReadonlyArray<RegExp> = [
  /\bsk-[A-Za-z0-9]{16,}\b/g, // OpenAI-style
  /\bgsk_[A-Za-z0-9]{16,}\b/g,
  /\bghp_[A-Za-z0-9]{20,}\b/g, // GitHub PAT
  /\bgho_[A-Za-z0-9]{20,}\b/g, // GitHub OAuth
  /\bgithub_pat_[A-Za-z0-9_]{20,}\b/g,
  /\bxox[baprs]-[A-Za-z0-9-]{10,}\b/g, // Slack
  /\bAKIA[0-9A-Z]{16}\b/g, // AWS access key id
  /\bgck_[A-Za-z0-9]{16,}\b/g, // GoCode api-key shape — never echo our own
  /\bBearer\s+[A-Za-z0-9._\-]{16,}/gi, // Authorization: Bearer <token>
];

/**
 * Assignment pattern: `key = "value"` / `token: value` etc. Here we KEEP the
 * `key=` prefix (and optional quote) for readability and mask only the value.
 * Uses NAMED capture groups so the substitution never depends on positional
 * args — `$<prefix>`, `$<quote>` are unambiguous and immune to the offset/string
 * args that follow the groups in a replace callback.
 */
const ASSIGNMENT_PATTERN =
  /(?<prefix>\b(?:api[_-]?key|secret|password|passwd|token)\s*[:=]\s*)(?<quote>["']?)(?<value>[^\s"']{8,})\k<quote>/gi;

/** Redact secrets in a single string. Never throws; returns the masked copy. */
export function redactString(text: string): string {
  let out = text;
  // Whole-match token patterns — mask the entire match, no group arithmetic.
  for (const re of TOKEN_PATTERNS) {
    out = out.replace(re, MASK);
  }
  // Assignment pattern — keep `key=`+quote, mask only the value, via NAMED groups.
  out = out.replace(ASSIGNMENT_PATTERN, (...args) => {
    const groups = args[args.length - 1] as
      | { prefix?: string; quote?: string }
      | undefined;
    const prefix = groups?.prefix ?? "";
    const quote = groups?.quote ?? "";
    return `${prefix}${quote}${MASK}${quote}`;
  });
  return out;
}

/** Apply redaction to every message's content. Returns a new array. */
function redactMessages(messages: TranscriptMessage[]): TranscriptMessage[] {
  return messages.map((m) => ({ ...m, content: redactString(m.content) }));
}

/** Byte length of a string under UTF-8. */
function byteLen(s: string): number {
  return Buffer.byteLength(s, "utf8");
}

/** Result of {@link sanitiseTranscript}: cleaned transcript + what we did. */
export interface SanitiseResult {
  transcript: CapturedTranscript;
  /** True when the size cap forced us to drop the oldest message(s). */
  truncated: boolean;
  /** How many oldest messages were dropped to fit the cap. */
  droppedOldest: number;
  /** Approx serialized size of the messages we kept (bytes). */
  bytes: number;
}

/**
 * Redact secrets, then cap total size by dropping OLDEST messages until the
 * serialized `messages` array fits `maxBytes`. We always keep at least the most
 * recent message even if it alone exceeds the cap (we then hard-truncate that
 * single message's content). Never mutates the input.
 */
export function sanitiseTranscript(
  input: CapturedTranscript,
  maxBytes: number = DEFAULT_MAX_BYTES,
): SanitiseResult {
  const redacted = redactMessages(input.messages);

  // Drop oldest until the kept tail fits. Iterate from the end (newest) back.
  let kept: TranscriptMessage[] = [...redacted];
  let droppedOldest = 0;
  const sizeOf = (msgs: TranscriptMessage[]): number => byteLen(JSON.stringify(msgs));

  while (kept.length > 1 && sizeOf(kept) > maxBytes) {
    kept = kept.slice(1); // drop the oldest
    droppedOldest += 1;
  }

  // Edge: a single remaining message still over cap → hard-truncate its content.
  if (kept.length === 1 && sizeOf(kept) > maxBytes) {
    const only = kept[0];
    // Reserve some room for the JSON envelope + marker.
    const marker = "\n\n…[truncated to fit size cap]";
    const budget = Math.max(0, maxBytes - byteLen(JSON.stringify({ ...only, content: "" })) - byteLen(marker));
    kept = [{ ...only, content: only.content.slice(0, budget) + marker }];
  }

  return {
    transcript: { ...input, messages: kept },
    truncated: droppedOldest > 0 || kept.length !== redacted.length,
    droppedOldest,
    bytes: sizeOf(kept),
  };
}
