import { test } from "node:test";
import assert from "node:assert/strict";
import { sanitizeContent, deriveTitleFromMessages } from "../src/sanitize.js";

test("strips <timestamp> blocks entirely", () => {
  const out = sanitizeContent(
    "<timestamp>Wednesday, Jun 10, 2026, 7:41 PM (UTC+10)</timestamp> hello",
  );
  assert.equal(out, "hello");
});

test("unwraps <user_query> keeping the human's words", () => {
  const out = sanitizeContent(
    "<timestamp>x</timestamp> <user_query> fix the payment bug </user_query>",
  );
  assert.equal(out, "fix the payment bug");
});

test("drops [Image] <image_files> blocks (the screenshot junk)", () => {
  const input =
    "[Image] <image_files>\n1. /tmp/a.png\nThese images can be copied for use in other locations.\n</image_files> <user_query>check this</user_query>";
  const out = sanitizeContent(input);
  assert.equal(out, "check this");
  assert.ok(!out.includes("image_files"));
  assert.ok(!out.includes("[Image]"));
});

test("drops harness context dumps (open_and_recently_viewed_files)", () => {
  const out = sanitizeContent(
    "real prompt\n<open_and_recently_viewed_files>\nlots of file paths\n</open_and_recently_viewed_files>",
  );
  assert.equal(out, "real prompt");
});

test("drops <manually_attached_skills> blocks (the SKILL.md wall-of-text junk)", () => {
  const input =
    "<manually_attached_skills>\nSkill Name: ralph-progress\nPath: /x/SKILL.md\nSKILL.md content:\n# Ralph Progress — Morning Report\nlots and lots of skill body\n</manually_attached_skills>\n<user_query>check the progress</user_query>";
  const out = sanitizeContent(input);
  assert.equal(out, "check the progress");
  assert.ok(!out.includes("manually_attached_skills"));
  assert.ok(!out.includes("SKILL.md"));
  assert.ok(!out.includes("Ralph Progress"));
});

test("drops the skill-catalogue envelopes (available_skills / agent_skills)", () => {
  for (const tag of ["available_skills", "agent_skills", "manually_attached_skill"]) {
    const out = sanitizeContent(
      `<${tag}>\nplumbing the human never wrote\n</${tag}>\n<user_query>real ask</user_query>`,
    );
    assert.equal(out, "real ask", `tag <${tag}> should be dropped`);
  }
});

test("does NOT drop generic <rules> blocks a human might type in prose", () => {
  // We deliberately only strip harness-SPECIFIC skill tags, never generic
  // words like `rules`, so a real chat discussing an XML `<rules>` example
  // keeps its content (no silent data loss).
  const out = sanitizeContent(
    "Here are my <rules>\nno raw SQL\n</rules> — follow them.",
  );
  assert.ok(out.includes("<rules>"));
  assert.ok(out.includes("no raw SQL"));
});

test("title is derived from the real query, NOT a leading skills block", () => {
  // Mirrors the real bug: the skills block precedes <user_query> in the SAME
  // user message. After sanitize the block is gone, so the title is the ask.
  const raw =
    "<manually_attached_skills>\nSkill Name: ralph-progress\nSKILL.md content:\n# Ralph Progress\n</manually_attached_skills>\n<user_query>fix the attached skills tag please</user_query>";
  const cleaned = sanitizeContent(raw);
  const t = deriveTitleFromMessages([{ role: "user", content: cleaned }]);
  // Title is the real ask — NOT "<manuallyattachedskills>" (the bug).
  assert.equal(t, "fix the attached skills tag please");
  assert.ok(!t!.startsWith("<"), "title must never start with a raw tag");
  assert.ok(
    !t!.toLowerCase().includes("skill name"),
    "title must not leak the skills-block body",
  );
});

test("deriveTitleFromMessages skips a residual bare-tag line (future-proofing)", () => {
  // Even if some UNKNOWN wrapper tag survives sanitize, a line that is wholly
  // `<some_future_tag>` must never become the title — we skip to real content.
  const t = deriveTitleFromMessages([
    { role: "user", content: "<some_future_harness_block>\nthe actual human ask" },
  ]);
  assert.equal(t, "the actual human ask");
});

test("deriveTitleFromMessages skips a MARKDOWN-DECORATED bare tag line", () => {
  // A bare tag dressed up with a heading/quote marker (`# <tag>`, `> <tag>`)
  // must also be skipped — the marker is stripped BEFORE the bare-tag test,
  // so it can never sneak through and become the title.
  const t = deriveTitleFromMessages([
    { role: "user", content: "# <manually_attached_skills>\n> <user_info>\nthe real ask here" },
  ]);
  assert.equal(t, "the real ask here");
});

test("never edits inside fenced code blocks", () => {
  const input =
    "<user_query>explain this</user_query>\n```xml\n<timestamp>keep me</timestamp>\n```";
  const out = sanitizeContent(input);
  assert.ok(out.includes("<timestamp>keep me</timestamp>"));
  assert.ok(out.startsWith("explain this"));
});

test("is idempotent", () => {
  const once = sanitizeContent("<timestamp>t</timestamp> <user_query>hi</user_query>");
  const twice = sanitizeContent(once);
  assert.equal(once, twice);
});

test("all-plumbing message collapses to empty string", () => {
  assert.equal(sanitizeContent("<timestamp>only plumbing</timestamp>"), "");
  assert.equal(sanitizeContent(""), "");
});

test("deriveTitleFromMessages uses first user line, stripped of markdown", () => {
  const t = deriveTitleFromMessages([
    { role: "system", content: "sys" },
    { role: "user", content: "## **Fix** the `payment` flow\nmore detail" },
    { role: "assistant", content: "ok" },
  ]);
  assert.equal(t, "Fix the payment flow");
});

test("deriveTitleFromMessages clips long titles with an ellipsis", () => {
  const long = "a".repeat(200);
  const t = deriveTitleFromMessages([{ role: "user", content: long }], 80)!;
  assert.ok(t.length <= 80);
  assert.ok(t.endsWith("…"));
});

test("deriveTitleFromMessages returns undefined with no user message", () => {
  assert.equal(
    deriveTitleFromMessages([{ role: "assistant", content: "hi" }]),
    undefined,
  );
});
