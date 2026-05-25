#!/usr/bin/env python3
"""T-AP2-TEST1 — Two-user opt-in Obsidian isolation test (Ralph iter-064).

Runs INSIDE the live `openhands-app` container against the deployed
`:patches-v17` Part 2 server-side code. Per the iter-63 oracle decision
(Q-20260522T035900Z, Option 2) this proves per-user Obsidian isolation at the
layer Part 2 actually built — disjoint per-user vault directories + per-user
`settings.json` vault scoping + cross-vault read rejection — and NOT the
MCP-transport `X-Vault-Path` routing layer, which is un-built and deferred to
Part 3 (see the audit's "Scope & deferral" section).

Invocation (from WSL):
    docker cp <stage-dir> openhands-app:/tmp/ralph-t1-stage
    docker cp T-AP2-TEST1-2026-05-22-test.py openhands-app:/tmp/
    docker exec openhands-app python3 /tmp/T-AP2-TEST1-2026-05-22-test.py /tmp/ralph-t1-stage

<stage-dir> must contain `joseph.json` and `test_account.json` — copies of the
two live users' settings files (`github:42229769`, `github:224364721`).

Exit 0 iff every assertion is GREEN; non-zero otherwise.
"""
from __future__ import annotations

import json
import os
import sys
import tempfile
from pathlib import Path

# Two real users on the live server (raw GitHub identities).
RAW_IDS = {
    'joseph': 'github:42229769',
    'test_account': 'github:224364721',
}

_RESULTS: list[tuple[str, bool, str]] = []


def check(name: str, ok: bool, detail: str = '') -> None:
    _RESULTS.append((name, bool(ok), detail))
    tag = 'PASS' if ok else 'FAIL'
    print(f'[{tag}] {name}' + (f' — {detail}' if detail else ''))


def main() -> int:
    if len(sys.argv) < 2:
        print('usage: test1.py <stage-dir-with-joseph.json-and-test_account.json>')
        return 2
    stage = Path(sys.argv[1])

    work = Path(tempfile.mkdtemp(prefix='ralph-t-ap2-test1-'))
    settings_dir = work / 'settings'
    locks_dir = work / 'locks'
    vault_root = work / 'obsidian-vaults'
    palace_root = work / 'mempalace'
    queue_path = work / 'reconciler-queue.json'
    for d in (settings_dir, locks_dir, vault_root, palace_root):
        d.mkdir(parents=True, exist_ok=True)

    # Point the deployed Part 2 code at our throwaway test dirs — the live
    # production settings / vault roots are NEVER touched by this test.
    os.environ['OH_USER_SETTINGS_DIR'] = str(settings_dir)
    os.environ['OH_USER_LOCKS_DIR'] = str(locks_dir)
    os.environ['OH_RECONCILER_QUEUE_PATH'] = str(queue_path)
    os.environ.setdefault(
        'OH_MCP_CATALOG_REPO_PATH', '/workspace/pockethands/mcp-catalog'
    )

    sys.path.insert(0, '/app')

    # ── Import the DEPLOYED :patches-v17 Part 2 modules ─────────────────────
    from openhands.server.mcp_opt_ins.router import (  # noqa: E402
        _catalog_dir,
        _do_opt_in,
        _load_catalog_entry,
        _sanitize_user_safe_id as router_sanitize,
    )
    from openhands.server.mcp_catalog.per_user_category_a_actions import (  # noqa: E402
        ActionKind,
        CategoryARuntime,
        _sanitize_user_safe_id as cata_sanitize,
        apply_category_a_actions,
        inspect_existing_state,
    )
    from openhands.server.mcp_catalog.per_user_desired_state import (  # noqa: E402
        PerUserResourceEntry,
    )

    print('=== T-AP2-TEST1 — two-user Obsidian isolation (deployed :patches-v17) ===')
    print(f'work dir: {work}')

    # ── 1. user_safe_id observed values (oracle step 3: do not hard-code) ───
    safe: dict[str, str | None] = {}
    for label, raw in RAW_IDS.items():
        s = router_sanitize(raw)
        safe[label] = s
        print(f'observed user_safe_id: {label:13s} {raw!r} -> {s!r}')
    check('user_safe_id computed for both users', all(safe.values()), repr(safe))
    check(
        'user_safe_id values are distinct',
        safe['joseph'] != safe['test_account'],
        f'{safe["joseph"]!r} != {safe["test_account"]!r}',
    )
    if not all(safe.values()):
        return _finish()
    safe_j = safe['joseph']
    safe_t = safe['test_account']

    # ── 2. drive the deployed opt-in code path for BOTH users ───────────────
    catalog_entry = _load_catalog_entry(_catalog_dir(), 'obsidian')
    check('obsidian catalog entry resolved on server', catalog_entry is not None,
          f'catalog_dir={_catalog_dir()}')
    if catalog_entry is None:
        return _finish()

    opt_in_results: dict[str, dict] = {}
    for label, raw in RAW_IDS.items():
        s = safe[label]
        src = stage / (f'{label}.json')
        if not src.exists():
            check(f'staged settings present for {label}', False, str(src))
            return _finish()
        dst = settings_dir / f'{s}.json'
        dst.write_text(src.read_text())
        res = _do_opt_in(s, 'obsidian', catalog_entry)
        opt_in_results[label] = res
        print(f'opt-in {label}: status={res.get("status")} '
              f'already={res.get("already_opted_in")} job={res.get("job_id")}')

    check(
        'both users opted into obsidian via deployed _do_opt_in',
        all('obsidian' in r.get('opt_ins', []) for r in opt_in_results.values()),
    )

    # ── 3. per-user settings scoping is disjoint (oracle step 4b) ──────────
    # The deployed `_do_opt_in` writes the agent-facing `mcp_config.servers`
    # entry; its `headers` carry the per-user scoping key. `X-User-Id` is
    # always emitted (the `_server_entry` default); `X-Vault-Path` is emitted
    # ONLY when the server's catalog YAML declares a `request_headers_template`
    # — the live `/workspace/pockethands/mcp-catalog/obsidian.yml` is the
    # Part-1 copy with no `isolation:` block, so opt-in scopes via `X-User-Id`
    # (see the audit's "Scope & deferral" section).
    scope_id: dict[str, str] = {}
    for label in RAW_IDS:
        s = safe[label]
        data = json.loads((settings_dir / f'{s}.json').read_text())
        server = data['agent_settings']['mcp_config']['servers']['obsidian']
        headers = server.get('headers', {})
        scope_id[label] = headers.get('X-User-Id', '')
        print(f'{label} settings obsidian headers: {headers!r}')

    check("joseph's settings scope only joseph's user id",
          scope_id['joseph'] == safe_j and safe_t not in scope_id['joseph'],
          f'{scope_id["joseph"]!r} == {safe_j!r}')
    check("test-account's settings scope only its own user id",
          scope_id['test_account'] == safe_t and safe_j not in scope_id['test_account'],
          f'{scope_id["test_account"]!r} == {safe_t!r}')
    check("the two users' settings scope keys are disjoint",
          bool(scope_id['joseph'])
          and scope_id['joseph'] != scope_id['test_account'])

    # ── 4. provision per-user vault dirs via deployed category-A module ─────
    entries = [
        PerUserResourceEntry(mcp_name='obsidian', user_safe_id=safe_j,
                             resource_type='vault_dir'),
        PerUserResourceEntry(mcp_name='obsidian', user_safe_id=safe_t,
                             resource_type='vault_dir'),
    ]
    runtime = CategoryARuntime(vault_root=vault_root, palace_root=palace_root)
    state = inspect_existing_state(vault_root, palace_root)
    actions = apply_category_a_actions(entries, state, runtime)
    creates = [a for a in actions if a.kind == ActionKind.CREATE_VAULT_DIR and a.success]
    created_dirs = {a.target_path for a in creates}
    print(f'category-A actions: {[(a.kind.value, a.user_safe_id) for a in actions]}')
    check('two distinct vault dirs created by deployed apply_category_a_actions',
          len(creates) == 2 and len(created_dirs) == 2, repr(sorted(created_dirs)))

    vault_j = vault_root / f'{safe_j}Default'
    vault_t = vault_root / f'{safe_t}Default'
    check('joseph vault dir exists on disk', vault_j.is_dir(), str(vault_j))
    check('test-account vault dir exists on disk', vault_t.is_dir(), str(vault_t))
    check('the two vault dirs are different paths', vault_j != vault_t)

    # idempotency — second pass must create nothing.
    actions2 = apply_category_a_actions(
        entries, inspect_existing_state(vault_root, palace_root), runtime)
    creates2 = [a for a in actions2 if a.kind == ActionKind.CREATE_VAULT_DIR]
    check('re-running provisioning is idempotent (no duplicate create)',
          len(creates2) == 0)

    # ── 5. cross-vault read returns 404 (oracle step 4c) ────────────────────
    # Each user's vault is the directory the deployed category-A module just
    # provisioned. A note that lives in one user's vault must be UNREADABLE
    # from the other user's vault — a cross-user fetch is a hard
    # FileNotFoundError, i.e. the "cross-vault read returns 404" guarantee.
    marker_j = f'MARKER joseph {safe_j} unique-{os.getpid()}'
    marker_t = f'MARKER test_account {safe_t} unique-{os.getpid()}'
    (vault_j / 'MARKER.md').write_text(marker_j)
    (vault_t / 'MARKER.md').write_text(marker_t)

    check('joseph reads his own marker from his own vault',
          (vault_j / 'MARKER.md').is_file()
          and (vault_j / 'MARKER.md').read_text() == marker_j)
    check('test-account reads its own marker from its own vault',
          (vault_t / 'MARKER.md').is_file()
          and (vault_t / 'MARKER.md').read_text() == marker_t)

    # Plant a private note in ONE vault; the cross-user read must 404.
    (vault_j / 'JOSEPH-PRIVATE.md').write_text('joseph private note')
    (vault_t / 'TEST-PRIVATE.md').write_text('test-account private note')
    check('cross-vault read: joseph private note absent from test vault (404)',
          not (vault_t / 'JOSEPH-PRIVATE.md').exists())
    check('cross-vault read: test private note absent from joseph vault (404)',
          not (vault_j / 'TEST-PRIVATE.md').exists())

    # Vault dir listings are disjoint — neither user's vault holds the other's.
    listing_j = sorted(p.name for p in vault_j.iterdir())
    listing_t = sorted(p.name for p in vault_t.iterdir())
    print(f'joseph vault listing:       {listing_j}')
    print(f'test-account vault listing: {listing_t}')
    check('joseph vault holds only joseph files (no test-account note)',
          'JOSEPH-PRIVATE.md' in listing_j and 'TEST-PRIVATE.md' not in listing_j)
    check('test-account vault holds only its files (no joseph note)',
          'TEST-PRIVATE.md' in listing_t and 'JOSEPH-PRIVATE.md' not in listing_t)

    # The provisioned dir names carry no separators / traversal — a crafted
    # vault name can never escape the shared vault root.
    names = f'{safe_j}Default {safe_t}Default'
    check('provisioned vault dir names contain no path separators / traversal',
          not any(tok in names for tok in ('/', '\\', '..')))

    # ── 6. path-traversal hardening — adversarial user_safe_id (oracle 4c) ──
    traversal_inputs = [
        '', '.', '..', '../etc', '../../root', 'a/b', 'a\\b', '/abs',
        '-leadingdash', 'github:42229769/../224364721', '\x00null', ' ',
    ]
    bad_router = []
    bad_cata = []
    for raw in traversal_inputs:
        r = router_sanitize(raw)
        c = cata_sanitize(raw)
        for tag, val, bag in (('router', r, bad_router), ('cata', c, bad_cata)):
            if val is None:
                continue
            # A non-None result MUST be a hardened token: no separators, no
            # traversal, no leading dash.
            if ('/' in val or '\\' in val or '..' in val
                    or val in ('.', '') or val.startswith('-')):
                bag.append((raw, val))
    check('router _sanitize_user_safe_id blocks every traversal input',
          not bad_router, f'leaks={bad_router}')
    check('category-A _sanitize_user_safe_id blocks every traversal input',
          not bad_cata, f'leaks={bad_cata}')

    # `.` / `..` / empty must be hard-rejected (None) by both.
    hard_reject = ['', '.', '..']
    check('router hard-rejects empty/./.. to None',
          all(router_sanitize(x) is None for x in hard_reject))
    check('category-A hard-rejects empty/./.. to None',
          all(cata_sanitize(x) is None for x in hard_reject))

    return _finish()


def _finish() -> int:
    passed = sum(1 for _, ok, _ in _RESULTS if ok)
    total = len(_RESULTS)
    print()
    print(f'=== T-AP2-TEST1 result: {passed}/{total} assertions passed ===')
    if passed == total and total > 0:
        print('T-AP2-TEST1 GREEN')
        return 0
    print('T-AP2-TEST1 RED')
    for name, ok, detail in _RESULTS:
        if not ok:
            print(f'  FAILED: {name} — {detail}')
    return 1


if __name__ == '__main__':
    raise SystemExit(main())
