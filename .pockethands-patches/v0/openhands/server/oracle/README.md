# PocketHands Learned Oracle (server-side store) — PRD §5

Per-user memory for the Ralph in-loop oracle so it learns to answer
clarifying questions the way each user would.

Store root: `/.openhands/users/github:<id>/oracle/` — the `<id>` is the
canonical `user_id` from `get_user_id()` (JWT `sub`) in
`server/auth/github_oauth_user_auth.py`; isolated per user, NEVER shared,
survives restarts. Derive `user_id` ONLY from `sub`, never from a request body.

- `decisions.jsonl` — append-only log of resolved questions (one JSON record/line)
- `index/` — optional local vector index for semantic recall
- `calibration.json` — rolling confidence-calibration stats (per-category agreement, Brier)
