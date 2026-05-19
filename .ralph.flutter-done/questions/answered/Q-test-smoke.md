---
question_file: .ralph/questions/pending/Q-test-smoke.md
iter: 1
task: "[ ] Riverpod, go_router, dio set up"
answered_at: 2026-05-18T21:42:00Z
answered_by: ralph-oracle
oracle_model: cc/claude-opus-4-7
sentinel_consulted: false
sentinel_verdict: not_consulted
confidence: high
---
# Decision

Add `flutter_riverpod` (not `hooks_riverpod`) to `pubspec.yaml`, alongside `riverpod_annotation` and the code-gen dev deps.

## Reasoning (max 8 lines)

- PRD §6.1 says: "State management: Riverpod 2 (annotations + code-gen). Simpler than Bloc for an app this size." — it picks Riverpod but is silent on the hooks variant.
- **Minimal scope wins.** `hooks_riverpod` pulls in `flutter_hooks` as a second mental model on top of Riverpod; nothing else in the PRD (composer, voice, @file UI, polling) requires hooks.
- **Reversibility wins ties.** Going `flutter_riverpod` → `hooks_riverpod` later is a pubspec swap + opt-in `HookConsumerWidget` per screen. The reverse forces rewriting every hook-based widget.
- **Stack idiom.** The annotation-based code-gen flow (`@riverpod` + `riverpod_generator`) is documented against `flutter_riverpod` as the default in Riverpod's own docs.
- **Asker's default guess matches.** They'd pick option 1 and the reasoning ("fewer concepts to teach future maintainers; can add hooks later if needed") is correct.
- Not high-stakes / not architectural in the Sentinel sense — skipped Sentinel.

## What the next iteration should do

1. Add to `pubspec.yaml` under `dependencies`:
   - `flutter_riverpod: ^2.5.1`
   - `riverpod_annotation: ^2.3.5`
2. Add to `pubspec.yaml` under `dev_dependencies`:
   - `riverpod_generator: ^2.4.0`
   - `build_runner: ^2.4.11`
   - `riverpod_lint: ^2.3.10`
   - `custom_lint: ^0.6.4`
3. Also add `go_router: ^14.2.0` and `dio: ^5.7.0` to `dependencies` (those are part of the same tracker task).
4. Wrap the app's root widget in `ProviderScope` inside `main.dart`.
5. Run `flutter pub get`, then `flutter analyze` and `flutter test` to satisfy the guardrails before checking the tracker box.
6. Do NOT add `flutter_hooks` or `hooks_riverpod`. If a future screen genuinely needs hook-style lifecycle, raise a new question then.

## Open follow-ups (optional)

- Decide later (around M4/M7 when the composer + voice UI lands) whether any single screen benefits enough from `flutter_hooks` to justify adding `hooks_riverpod` selectively. Default answer remains "no" unless a concrete pain point appears.
