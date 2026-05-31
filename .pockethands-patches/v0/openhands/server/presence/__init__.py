"""Lightweight per-user presence tracking for in-loop escalation routing (§3.4).

The Ralph **Learned Oracle** escalation pre-step (`oracle_escalation_mode`)
needs to decide, for the `both` mode, whether the user is reachable in the live
chat (route a question card into the conversation) or away (pause the loop +
fire a push + surface on the dashboard). That decision hinges on a cheap signal:
*is this user currently looking at the app / this conversation?*

This package is that signal. The Flutter client POSTs
`/api/v1/presence/heartbeat` while foregrounded (optionally tagged with the
open `conversation_id`); the §5.3 oracle driver GETs the same path to read it.
Presence is **ephemeral and per-user** — held in a process-wide
:class:`~openhands.server.presence.store.PresenceStore` with a short TTL — so a
stale heartbeat naturally decays to "unknown", and the escalation routing
defaults to **async** when presence is unknown (a question is NEVER dropped).

Crucially, presence is keyed on the authenticated JWT ``sub`` ONLY (never a
body/query user id), so it cannot be spoofed to force sync-vs-async delivery for
another user (PRD §3.4 AUTHZ).
"""

from openhands.server.presence.store import (
    PresenceStore,
    get_presence_store,
)

__all__ = ['PresenceStore', 'get_presence_store']
