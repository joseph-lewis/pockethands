# AC-7 — Test-suite green gate (flutter analyze + flutter test + touched backend pytest)

**Date:** 2026-06-01
**Ralph iter:** iter-009
**Branch:** ralph/20260601-030354
**PRD:** `.ralph/prd.md` §6 step 8 / §7 AC-7 / §8.1

AC-7 requires three verifications to be green after the AC-1..AC-6 changes
landed (backend reconciler fixes T-BE1/T-BE2/T-BE4 + the Flutter
`kRecommendedMcpsEnabled` flip T-FL1):

1. `flutter analyze` clean.
2. `flutter test` green including the global-MCP screen tests.
3. The **touched** backend `pytest` modules green.

This iter changed no production code — it is the verification gate that proves
the prior iters' changes leave the suite green.

## 1. `flutter analyze` — CLEAN

```
$ cd pockethands && flutter analyze
Analyzing pockethands...
No issues found! (ran in 2.9s)
```

PASS — zero analyzer issues.

## 2. `flutter test` — GREEN (scoped to the global-MCP screens)

Per the Ralph long-running-command guardrail (never run the whole `test/` tree
from an iter — 30-min budget), the run is scoped to the test files this PRD
touched / names in AC-7: `global_mcps_screen_test.dart` (named in AC-7) and
`mcp_global_screen_test.dart` (touched in iter-008 for the AC-6 flag flip; it
holds the ★ "Browse recommended" entry-point assertions).

```
$ cd pockethands && flutter test \
    test/global_mcps_screen_test.dart test/mcp_global_screen_test.dart --timeout=30s
...
00:02 +61: All tests passed!
```

PASS — 61 tests passed, 0 failed, including:
- `McpGlobalScreen production flag is ON and the default constructor wires it (AC-6)`
- `McpGlobalScreen shows the "Browse recommended" action under the production flag (AC-6)`
- `McpGlobalScreen hides the "Browse recommended" action when the flag is off`
- `McpGlobalScreen shows the "Browse recommended" action when the flag is on`

`global_mcps_screen_test.dart` (the recommended-MCPs Install/Uninstall screen)
is included and green.

## 3. Touched backend `pytest` — GREEN

Backend production modules touched across iters 1–7 (overlay tree):
- `.pockethands-patches/v0/openhands/server/mcp_catalog/per_user_desired_state.py`
- `.pockethands-patches/v0/openhands/server/mcp_catalog/background_reconciler.py`

Their test modules:

```
$ cd .pockethands-patches/v0 && ../../.venv-ralph/bin/python -m pytest \
    tests/mcp_catalog/test_per_user_desired_state.py \
    tests/mcp_catalog/test_background_reconciler.py \
    tests/mcp_catalog/test_two_user_same_mcp_isolation.py -q
.......................
23 passed, 1 warning in 0.17s
```

PASS — 23 passed. (The lone warning is a pre-existing
`PytestUnknownMarkWarning: pytest.mark.asyncio` on an async reconciler test —
not introduced by this PRD; the `pytest-asyncio` plugin is not installed in the
ralph venv. Not a failure.)

## Result

All three AC-7 verifications PASS:

| Gate | Result |
|------|--------|
| `flutter analyze` | CLEAN — No issues found |
| `flutter test` (global-MCP screens, incl. `global_mcps_screen_test.dart`) | 61 passed |
| Touched backend `pytest` | 23 passed |

AC-7 ✅. No production code changed this iter — this is the evidence record.
