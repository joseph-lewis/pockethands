---
tags: [project-doc, openhandapp, bugfix, sandbox, new-chat, blocker, prd]
date: 2026-06-01
status: planned
priority: P0-blocker
---

# GoCode — FIX: new chats crash with `provider_tokens must be a MappingProxyType` (P0 blocker)

## 1. Summary (one-paragraph)

Starting a new chat **against a selected repository** crashes the server during
the git-clone/setup step with:

```
TypeError: provider_tokens must be a MappingProxyType, got dict
```

The conversation-start stream is closed, and the Flutter app surfaces "Server
closed the stream before the sandbox was ready." This is a **hard, deterministic
backend bug** — it fails the same way on every attempt, so the client's
retry/"warming up" logic cannot recover from it. **This PRD is a one-line fix.**

This is NOT the warm-sandbox performance work
(`POCKETHANDS_WARM_SANDBOX_FAST_CHAT_START_PRD_2026-06-01.md`). This is the
blocker that prevents repo-backed chats from starting at all. Fix this FIRST.

## 2. Exact root cause (verified live on the v30 image, 2026-06-01)

`openhands/app_server/user/auth_user_context.py` →
`AuthUserContext.get_provider_handler()` (lines ~80-89) constructs a
`ProviderHandler` and passes the provider tokens as the **plain `dict`** returned
by `user_auth.get_provider_tokens()`:

```python
async def get_provider_handler(self):
    provider_handler = self._provider_handler
    if not provider_handler:
        provider_tokens = await self.user_auth.get_provider_tokens()
        assert provider_tokens is not None
        user_id = await self.get_user_id()
        provider_handler = ProviderHandler(
            provider_tokens=provider_tokens, external_auth_id=user_id   # <-- bare dict
        )
        self._provider_handler = provider_handler
    return provider_handler
```

But `ProviderHandler.__init__` in
`openhands/app_server/integrations/provider.py` (lines ~114-126) **hard-rejects**
anything that isn't a `MappingProxyType`:

```python
def __init__(self, provider_tokens: PROVIDER_TOKEN_TYPE, ...):
    if not isinstance(provider_tokens, MappingProxyType):
        raise TypeError(
            f'provider_tokens must be a MappingProxyType, got {type(provider_tokens).__name__}'
        )
```

The call path that triggers it for a new chat:

```
LiveStatusAppConversationService._start_app_conversation()
  -> run_setup_scripts()                         (app_conversation_service_base.py:323)
    -> clone_or_init_git_repo()                  (line ~657)
      -> user_context.get_authenticated_git_url(selected_repository)   (line ~689)
        -> AuthUserContext.get_authenticated_git_url()  (auth_user_context.py:92)
          -> self.get_provider_handler()                (auth_user_context.py:95 -> 80)
            -> ProviderHandler(provider_tokens=<dict>)  (auth_user_context.py:86)  ❌ raises TypeError
```

**The correct pattern already exists** elsewhere in the same codebase —
`openhands/app_server/git/git_router.py:80` wraps it properly:

```python
provider_tokens=MappingProxyType(provider_tokens),  # type: ignore[arg-type]
```

So `get_provider_handler` is simply missing the same wrap.

## 3. The fix (surgical, overlay only)

> Per AGENTS.md rule #1: do NOT edit backend Python on the Mac. This change is
> made in the repo overlay and baked into a new image via the runbook rebuild
> flow. Ralph performs the server work on WSL.

**File**: `.pockethands-patches/v0/openhands/app_server/user/auth_user_context.py`

1. Ensure the import is present at the top of the file:

   ```python
   from types import MappingProxyType
   ```

2. In `get_provider_handler`, wrap the tokens when constructing the handler:

   ```python
   provider_handler = ProviderHandler(
       provider_tokens=MappingProxyType(provider_tokens),
       external_auth_id=user_id,
   )
   ```

That is the entire functional change. Do not refactor anything else in this
PRD — keep the diff minimal so it's trivially reviewable and low-risk.

### Defensive consideration (optional, only if trivially safe)

`get_provider_tokens()` may already return a `MappingProxyType` in some code
paths. `MappingProxyType(MappingProxyType(...))` is valid in Python (it accepts
any mapping), so an unconditional wrap is safe. Do NOT add an `isinstance`
branch unless a test proves it's needed — keep it one line.

## 4. Tasks

- **T1** — Add/confirm `from types import MappingProxyType` import in
  `auth_user_context.py`.
- **T2** — Wrap `provider_tokens` in `MappingProxyType(...)` at the
  `ProviderHandler(...)` construction in `get_provider_handler`.
- **T3** — Unit test: construct an `AuthUserContext` whose `user_auth`
  returns a **plain dict** of provider tokens; assert `get_provider_handler()`
  returns a handler WITHOUT raising, and that the handler's `provider_tokens`
  is a `MappingProxyType`. Add a regression test asserting the old bare-dict
  path no longer raises `TypeError`.
- **T4** — Rebuild the image per `POCKETHANDS_DEPLOY_RUNBOOK.md` §2.5 and
  redeploy `openhands-app` on WSL.
- **T5** — Verify end-to-end: start a new chat with a selected repository
  (`joseph-lewis/<repo>`) and confirm it reaches READY (no
  "Server closed the stream" error, no `TypeError` in
  `docker logs openhands-app`).

## 5. Acceptance criteria

- A new chat with a **selected repository** starts successfully end-to-end on
  the live server (sandbox boots → repo clones → agent starts → READY).
- `docker logs openhands-app` shows NO
  `TypeError: provider_tokens must be a MappingProxyType` after the fix.
- The new unit test (T3) is green and fails on the pre-fix code.
- No regression to the empty-workspace (no repo selected) path, which does not
  call `get_authenticated_git_url`.

## 6. Verification (read-only host diagnostics)

After redeploy, confirm via:

- `docker logs openhands-app --tail 200 | grep -i "Error starting conversation\|MappingProxyType"`
  → should be empty for new starts.
- `docker ps` → a fresh `oh-agent-server-*` reaches `Up` and the conversation
  transitions past `PREPARING_REPOSITORY`/`RUNNING_SETUP_SCRIPT`.

## 7. Notes / context

- Found during live on-device testing on 2026-06-01: the app showed the
  retry banner (4/4) then "Server closed the stream before the sandbox was
  ready". Sandboxes themselves booted fine (5 healthy containers observed) —
  the crash is purely in the clone/setup provider-handler construction.
- This is independent of, and higher priority than, the warm-sandbox
  performance PRD. It must merge + deploy before the warm-up work is
  meaningful (a faster boot to a guaranteed crash is still a crash).
- The 422 `initial_message` serialization issue was a *different*, already-fixed
  bug on the Flutter client. This is the next layer underneath it.
