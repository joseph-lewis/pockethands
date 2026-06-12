// Tests for the notification deep-link wiring (2026-06-10): deriving the synced
// chat's external_chat_id + a body chat-title from the Cursor/Claude stop-hook
// stdin, so a tapped push opens the chat and names it.
import { test } from "node:test";
import assert from "node:assert/strict";
import { promises as fs } from "node:fs";
import os from "node:os";
import path from "node:path";
import { createHash } from "node:crypto";
import {
  deriveIdeChatId,
  ideChatIdFromHookStdin,
  chatTitleFromHookStdin,
  workspaceRootFromHookStdin,
} from "../src/on_stop.js";

// Re-implementation of gocode-sync's deriveExternalChatId — the deep-link id
// MUST match it byte-for-byte (notify can't import sync; this pins parity).
function syncDeriveExternalChatId(source: string, workspace: string, session: string): string {
  const basis = [source.toLowerCase().trim(), workspace.toLowerCase().trim(), session.trim()].join(
    "\u0000",
  );
  return createHash("sha256").update(basis).digest("hex").slice(0, 32);
}

test("deriveIdeChatId matches gocode-sync's deriveExternalChatId byte-for-byte", () => {
  const cases = [
    ["cursor", "/Users/me/src/Proj", "conv-9"],
    ["claude_code", "/work/repo", "sess-1"],
  ] as const;
  for (const [source, ws, sess] of cases) {
    assert.equal(
      deriveIdeChatId({ source, workspacePath: ws, ideSessionId: sess }),
      syncDeriveExternalChatId(source, ws, sess),
    );
  }
});

test("ideChatIdFromHookStdin: Cursor conversation_id → matching id", () => {
  const stdin = JSON.stringify({
    conversation_id: "conv-9",
    workspace_path: "/Users/me/src/Proj",
    status: "completed",
  });
  const id = ideChatIdFromHookStdin("cursor", "/fallback", stdin);
  assert.equal(id, syncDeriveExternalChatId("cursor", "/Users/me/src/Proj", "conv-9"));
});

test("ideChatIdFromHookStdin: Cursor transcript_path filename is the session id", () => {
  const stdin = JSON.stringify({
    transcript_path: "/home/u/.cursor/transcripts/abc123.jsonl",
    workspace_path: "/w/repo",
  });
  const id = ideChatIdFromHookStdin("cursor", "/w/repo", stdin);
  assert.equal(id, syncDeriveExternalChatId("cursor", "/w/repo", "abc123"));
});

test("ideChatIdFromHookStdin: claude source normalises to claude_code", () => {
  const stdin = JSON.stringify({ session_id: "s1", cwd: "/c" });
  assert.equal(
    ideChatIdFromHookStdin("claude", "/c", stdin),
    syncDeriveExternalChatId("claude_code", "/c", "s1"),
  );
});

test("ideChatIdFromHookStdin: no session id → undefined (push falls back to Home)", () => {
  assert.equal(ideChatIdFromHookStdin("cursor", "/c", JSON.stringify({ workspace_path: "/c" })), undefined);
  assert.equal(ideChatIdFromHookStdin("cursor", "/c", ""), undefined);
  assert.equal(ideChatIdFromHookStdin("cursor", "/c", "not json"), undefined);
});

test("chatTitleFromHookStdin: first user line, plumbing stripped", async () => {
  const dir = await fs.mkdtemp(path.join(os.tmpdir(), "gcnotify-"));
  const file = path.join(dir, "t.jsonl");
  const lines = [
    JSON.stringify({ role: "system", content: "sys" }),
    JSON.stringify({
      role: "user",
      content:
        "<timestamp>Wed Jun 10</timestamp> <user_query>Fix the payment method issue</user_query>",
    }),
    JSON.stringify({ role: "assistant", content: "ok" }),
  ].join("\n");
  await fs.writeFile(file, lines);
  const title = await chatTitleFromHookStdin(JSON.stringify({ transcript_path: file }));
  assert.equal(title, "Fix the payment method issue");
});

test("chatTitleFromHookStdin: prefers Claude's LAST ai-title over first-user-line", async () => {
  const dir = await fs.mkdtemp(path.join(os.tmpdir(), "gcnotify-"));
  const file = path.join(dir, "t.jsonl");
  const lines = [
    JSON.stringify({
      type: "user",
      message: { role: "user", content: "Fix the payment method issue" },
    }),
    // ai-title is refined over the chat's life — the LAST one is the real name.
    JSON.stringify({ type: "ai-title", aiTitle: "Payment work (early)" }),
    JSON.stringify({ type: "assistant", message: { role: "assistant", content: "ok" } }),
    JSON.stringify({ type: "ai-title", aiTitle: "Stripe webhook retry handling" }),
  ].join("\n");
  await fs.writeFile(file, lines);
  const title = await chatTitleFromHookStdin(JSON.stringify({ transcript_path: file }));
  assert.equal(title, "Stripe webhook retry handling");
});

test("chatTitleFromHookStdin: no ai-title (Cursor) → uses the LAST user prompt, not the first", async () => {
  const dir = await fs.mkdtemp(path.join(os.tmpdir(), "gcnotify-"));
  const file = path.join(dir, "t.jsonl");
  // Cursor agent transcripts carry only role/message — no ai-title record.
  // The notification should name the chat after the prompt that JUST finished
  // (the LAST user turn), so it reminds the user where they left off.
  const lines = [
    JSON.stringify({ role: "user", content: "Add a dark mode toggle" }),
    JSON.stringify({ role: "assistant", content: "done" }),
    JSON.stringify({ role: "user", content: "Now fix the broken login redirect" }),
    JSON.stringify({ role: "assistant", content: "ok" }),
  ].join("\n");
  await fs.writeFile(file, lines);
  const title = await chatTitleFromHookStdin(JSON.stringify({ transcript_path: file }));
  assert.equal(title, "Now fix the broken login redirect");
});

test("workspaceRootFromHookStdin: prefers workspace_path / roots over cwd", () => {
  assert.equal(
    workspaceRootFromHookStdin(JSON.stringify({ workspace_path: "/Users/me/src/alerc8", cwd: "/Users/me/.cursor" })),
    "/Users/me/src/alerc8",
  );
  assert.equal(
    workspaceRootFromHookStdin(JSON.stringify({ workspaceRoots: ["/Users/me/src/alerc8"] })),
    "/Users/me/src/alerc8",
  );
  assert.equal(
    workspaceRootFromHookStdin(JSON.stringify({ workspaceFolders: [{ uri: "file:///Users/me/src/alerc8" }] })),
    "/Users/me/src/alerc8",
  );
  // cwd is the last resort (still better than process.cwd() inside .cursor).
  assert.equal(workspaceRootFromHookStdin(JSON.stringify({ cwd: "/Users/me/src/alerc8" })), "/Users/me/src/alerc8");
  // No usable field → undefined (caller keeps process cwd).
  assert.equal(workspaceRootFromHookStdin(JSON.stringify({})), undefined);
  assert.equal(workspaceRootFromHookStdin(undefined), undefined);
  assert.equal(workspaceRootFromHookStdin("not json"), undefined);
});

test("chatTitleFromHookStdin: missing/garbage → undefined", async () => {
  assert.equal(await chatTitleFromHookStdin(undefined), undefined);
  assert.equal(await chatTitleFromHookStdin(JSON.stringify({})), undefined);
  assert.equal(
    await chatTitleFromHookStdin(JSON.stringify({ transcript_path: "/nope/missing.jsonl" })),
    undefined,
  );
});
