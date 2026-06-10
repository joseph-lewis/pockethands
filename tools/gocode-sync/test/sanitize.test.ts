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
