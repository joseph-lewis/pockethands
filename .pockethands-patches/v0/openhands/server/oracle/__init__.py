"""PocketHands Learned Oracle — per-user decision memory (PRD §5).

Overlay module for OpenHands. Records every resolved Ralph clarifying
question (oracle-auto-answered OR human-answered) into a per-user,
append-only store and learns to answer future questions "the way this
user would". See README.md for the on-disk layout.

User isolation is non-negotiable (PRD §5, §1.1): every path is anchored
on ``get_user_id()`` (the JWT ``sub``) from
``server/auth/github_oauth_user_auth.py`` — two users NEVER share a store.
"""
