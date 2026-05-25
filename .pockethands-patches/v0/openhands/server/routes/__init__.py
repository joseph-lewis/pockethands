"""HTTP route layer for the PocketHands OpenHands overlay.

Currently hosts `ralph` — the REST surface (`/api/v1/ralph/...`) that the
Flutter Pockethands client and the Ralph microagents drive (PRD §5.2). The
router is a thin adapter over `openhands.server.services.ralph_supervisor`.
"""
