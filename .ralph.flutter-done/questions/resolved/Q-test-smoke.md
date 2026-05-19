---
iter: 1
task: "[ ] Riverpod, go_router, dio set up"
asked_at: 2026-05-18T12:00:00Z
severity: minor
---
# Question

The PRD says "Riverpod 2 (annotations + code-gen)" but doesn't specify whether to use `flutter_riverpod` or `hooks_riverpod`. Which should I add to pubspec.yaml?

## Context

PRD section 6.1 "State management: Riverpod 2 (annotations + code-gen). Simpler than Bloc for an app this size."

## Options I considered

1. `flutter_riverpod` — standard, no hooks.
2. `hooks_riverpod` — adds `useRef`, `useEffect`-style hooks. Useful if we plan many small stateful widgets.

## My default guess (if forced)

Option 1, `flutter_riverpod` — fewer concepts to teach future maintainers; can add hooks later if needed.
