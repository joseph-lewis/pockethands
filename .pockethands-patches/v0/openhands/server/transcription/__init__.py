"""PocketHands voice-input transcription overlay (PRD §2.1).

Server-side Whisper transcription for the chat composer's mic button. Ships as
an OVERLAY in THIS repo (AGENTS.md rule 1) — NEVER hand-edited on the live box.

Modules:
  - ``backends``   — pluggable Whisper backend (``groq`` / ``openai`` / ``local``),
                     selected via ``POCKETHANDS_TRANSCRIPTION_BACKEND`` (default ``groq``).
  - ``context``    — FULL context-injection prompt builder (dictionary + code
                     symbols + recent conversation), truncated to the Whisper window.
  - ``dictionary`` — the learned personal dictionary, PER-USER ISOLATED by the JWT
                     ``sub`` (AGENTS.md rule 3). No cross-user read/merge path exists.
  - ``router``     — the FastAPI router mounted at ``/api/v1/transcription``.

Everything host-specific is env-var driven (§2.3 / §9), so the same overlay runs
unchanged on the home box and any future cloud host (the self-deploy guarantee).
"""
