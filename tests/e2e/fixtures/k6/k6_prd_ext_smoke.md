# K6 Smart-extension UX smoke PRD (§7.5)

Synthesises a deliberately long-running iter so the smart-extension
hang watchdog fires its productivity check. The single task is `sleep
3600 && echo done` so it lives past the default 1800s soft ceiling and
should be granted extensions while it keeps writing growth to
`agent.log`.

Pair this PRD with a `.ralph/config.json` override:
    "loop": {
      "hang_productive_grow_bytes": 1,
      "hang_max_extensions": 3
    }

## Tasks
- [ ] K6X-1 — sleep 3600 (synthesises a long-but-productive iter)
