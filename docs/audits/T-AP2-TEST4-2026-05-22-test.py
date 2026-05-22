#!/usr/bin/env python3
"""T-AP2-TEST4 — Brother default-OFF test (iter-070).

Runs INSIDE the live `openhands-app` container against the deployed
`:patches-v17` Part 2 server-side code. Proves the PRD §3.1 / §6.1
"default to OFF" principle: a brand-new user (a fresh GitHub account that
just signed in and has never tapped a single Global-MCP toggle) has ZERO
MCP footprint —

  * `mcp_opt_ins == []` once his first-sign-in settings file is normalised,
  * the deployed desired-state builder (RC1) plans NOTHING for him,
  * the deployed category-A reconciler (RC3a) creates no vault / palace dir
    and calls Sentinel `ensure_prefix` zero times for his user_safe_id,
  * the deployed category-C reconciler (RC3c) creates no container for him,
  * the live deployed server has no `oh-mcp-*` container, no vault dir and
    no palace dir bearing his user_safe_id.

Every "creates nothing for brother" assertion is paired with a POSITIVE
CONTROL against a synthetic *opted-in* user run through the very same
deployed code path — so a GREEN result cannot be the trivial consequence of
the reconciler being a global no-op. (The full opted-in provisioning path —
real vault dirs, real per-user containers — was already proven end-to-end by
T-AP2-TEST1 / T-AP2-TEST2 against this same `:patches-v17` image.)

Two synthetic identities are used; neither is a real GitHub account, exactly
as T-AP2-TEST1/2 synthesised their users via fixtures rather than real OAuth
(two GitHub-OAuth logins are a human-only resource — PRD §13.3):

  brother  github:198765432  -> user_safe_id github-198765432  (fresh, OFF)
  optedin  github:55500142   -> user_safe_id github-55500142   (control)

Invocation (from WSL, see run-test4.sh):
    docker cp <stage>  openhands-app:/tmp/ralph-iter70-t4-stage
    docker cp test4.py openhands-app:/tmp/ralph-iter70-test4.py
    docker exec openhands-app python3 /tmp/ralph-iter70-test4.py /tmp/ralph-iter70-t4-stage

<stage> must contain `brother.json`, `optedin.json` and a `catalog/`
directory holding the Part-2 catalog YAMLs (with `isolation:` blocks).

Exit 0 iff every assertion is GREEN; non-zero otherwise.
"""
from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

# Synthetic identities — see module docstring. Raw GitHub id form is what the
# first-sign-in settings file carries; the deployed sanitiser derives the
# user_safe_id.
BROTHER_RAW = 'github:198765432'
OPTEDIN_RAW = 'github:55500142'

_RESULTS: list[tuple[str, bool, str]] = []


def check(name: str, ok: bool, detail: str = '') -> None:
    _RESULTS.append((name, bool(ok), detail))
    print(f'[{"PASS" if ok else "FAIL"}] {name}' + (f' — {detail}' if detail else ''))


def _docker(*args: str, timeout: int = 60) -> subprocess.CompletedProcess:
    return subprocess.run(
        ['docker', *args], capture_output=True, text=True, timeout=timeout
    )


class _RecordingSentinel:
    """Fake SentinelCaller — records every call so the test can assert that
    NO sentinel prefix is ensured for brother."""

    def __init__(self) -> None:
        self.ensure_calls: list[str] = []
        self.soft_calls: list[str] = []
        self.hard_calls: list[str] = []

    def ensure_prefix(self, user_safe_id: str) -> None:
        self.ensure_calls.append(user_safe_id)

    def soft_delete_prefix(self, user_safe_id: str) -> None:
        self.soft_calls.append(user_safe_id)

    def hard_delete_prefix(self, user_safe_id: str) -> None:
        self.hard_calls.append(user_safe_id)


class _FakeRun:
    """Minimal stand-in for reconciler.CompletedRun (returncode/stdout/stderr)."""

    def __init__(self, rc: int = 0, out: str = '', err: str = '') -> None:
        self.returncode = rc
        self.stdout = out
        self.stderr = err


def _fake_docker_runner(argv, timeout=None):  # noqa: ANN001 — DockerRunner shape
    """Records nothing, always succeeds — used ONLY for the category-C
    positive control so it never touches the real Docker daemon."""
    return _FakeRun(0, 'fake-container-id\n', '')


def main() -> int:
    if len(sys.argv) < 2:
        print('usage: test4.py <stage-dir-with-brother.json-optedin.json-catalog/>')
        return 2
    stage = Path(sys.argv[1])

    work = Path(tempfile.mkdtemp(prefix='ralph-iter70-t4-'))
    settings_only_brother = work / 'settings-brother'
    settings_both = work / 'settings-both'
    vault_root = work / 'vaults'
    palace_root = work / 'palaces'
    c_data_root = work / 'cdata'
    for d in (settings_only_brother, settings_both, vault_root, palace_root,
              c_data_root):
        d.mkdir(parents=True, exist_ok=True)

    sys.path.insert(0, '/app')

    # ── Import the DEPLOYED :patches-v17 Part 2 modules ─────────────────────
    from openhands.app_server.agent_settings_part2 import (  # noqa: E402
        normalize_agent_settings,
        opt_ins_as_entries,
        opt_ins_as_strings,
    )
    from openhands.server.mcp_catalog.per_user_desired_state import (  # noqa: E402
        PerUserContainerEntry,
        PerUserPerProjectContainerEntry,
        PerUserResourceEntry,
        build_desired_state,
    )
    from openhands.server.mcp_catalog.per_user_category_a_actions import (  # noqa: E402
        ActionKind as AKindA,
        CategoryAExistingState,
        CategoryARuntime,
        apply_category_a_actions,
        _sanitize_user_safe_id,
    )
    from openhands.server.mcp_catalog.per_user_category_c_actions import (  # noqa: E402
        ActionKind as AKindC,
        CategoryCExistingState,
        CategoryCRuntime,
        apply_category_c_actions,
        default_category_c_configs,
    )

    print('=== T-AP2-TEST4 — brother default-OFF (deployed :patches-v17) ===')
    print(f'work dir: {work}')

    try:
        return _run(
            stage, settings_only_brother, settings_both, vault_root,
            palace_root, c_data_root,
            normalize_agent_settings, opt_ins_as_strings, opt_ins_as_entries,
            build_desired_state, PerUserResourceEntry, PerUserContainerEntry,
            PerUserPerProjectContainerEntry,
            AKindA, CategoryAExistingState, CategoryARuntime,
            apply_category_a_actions, _sanitize_user_safe_id,
            AKindC, CategoryCExistingState, CategoryCRuntime,
            apply_category_c_actions, default_category_c_configs,
        )
    finally:
        shutil.rmtree(work, ignore_errors=True)


def _run(
    stage, settings_only_brother, settings_both, vault_root, palace_root,
    c_data_root,
    normalize_agent_settings, opt_ins_as_strings, opt_ins_as_entries,
    build_desired_state, PerUserResourceEntry, PerUserContainerEntry,
    PerUserPerProjectContainerEntry,
    AKindA, CategoryAExistingState, CategoryARuntime,
    apply_category_a_actions, _sanitize_user_safe_id,
    AKindC, CategoryCExistingState, CategoryCRuntime,
    apply_category_c_actions, default_category_c_configs,
) -> int:
    brother_src = stage / 'brother.json'
    optedin_src = stage / 'optedin.json'
    catalog_dir = stage / 'catalog'
    for label, p in (('brother.json', brother_src), ('optedin.json', optedin_src)):
        check(f'staged fixture present: {label}', p.exists(), str(p))
    check('staged catalog/ dir present', catalog_dir.is_dir(), str(catalog_dir))
    if not (brother_src.exists() and optedin_src.exists() and catalog_dir.is_dir()):
        return _finish()

    # ── sanitised ids (do not hard-code — derive via the deployed sanitiser) ─
    brother_safe = _sanitize_user_safe_id(BROTHER_RAW)
    optedin_safe = _sanitize_user_safe_id(OPTEDIN_RAW)
    print(f'brother:  raw={BROTHER_RAW!r} -> user_safe_id={brother_safe!r}')
    print(f'optedin:  raw={OPTEDIN_RAW!r} -> user_safe_id={optedin_safe!r}')
    check('brother user_safe_id derived', bool(brother_safe), repr(brother_safe))
    check('optedin user_safe_id derived', bool(optedin_safe), repr(optedin_safe))
    check('the two synthetic user_safe_ids are distinct',
          brother_safe != optedin_safe, f'{brother_safe!r} != {optedin_safe!r}')
    if not (brother_safe and optedin_safe):
        return _finish()

    # ════════════════════════════════════════════════════════════════════════
    # G1 — Fresh-user settings shape (PRD §3.1 "default to OFF", §6.1)
    # ════════════════════════════════════════════════════════════════════════
    raw_brother = json.loads(brother_src.read_text())
    raw_agent = raw_brother.get('agent_settings', {})
    check("brother's first-sign-in settings carry NO mcp_opt_ins key "
          "(truly pre-opt-in)",
          'mcp_opt_ins' not in raw_agent,
          f'agent_settings keys = {sorted(raw_agent)}')
    check("brother's agent has an empty mcp_config.servers (agent sees zero MCPs)",
          raw_agent.get('mcp_config', {}).get('servers', {}) == {},
          repr(raw_agent.get('mcp_config', {}).get('servers')))

    normalized = normalize_agent_settings(json.loads(brother_src.read_text()))
    nagent = normalized['agent_settings']
    check("normalize_agent_settings backfills brother's mcp_opt_ins to []",
          nagent.get('mcp_opt_ins') == [], repr(nagent.get('mcp_opt_ins')))
    check("normalize_agent_settings backfills brother's mcp_resources to {}",
          nagent.get('mcp_resources') == {}, repr(nagent.get('mcp_resources')))
    check("normalize_agent_settings backfills brother's mcp_opt_in_history to []",
          nagent.get('mcp_opt_in_history') == [],
          repr(nagent.get('mcp_opt_in_history')))
    check('opt_ins_as_strings(brother) == []',
          opt_ins_as_strings(nagent.get('mcp_opt_ins')) == [])
    check('opt_ins_as_entries(brother) == []',
          opt_ins_as_entries(nagent.get('mcp_opt_ins')) == [])

    # ════════════════════════════════════════════════════════════════════════
    # G2 — Deployed desired-state builder (RC1) plans NOTHING for brother
    # ════════════════════════════════════════════════════════════════════════
    # Stage a settings dir with ONLY brother.
    (settings_only_brother / f'{brother_safe}.json').write_text(
        brother_src.read_text())
    rpt_b = build_desired_state(settings_only_brother, catalog_dir)
    check('desired-state build scanned exactly 1 user (brother only)',
          rpt_b.users_scanned == 1, f'users_scanned={rpt_b.users_scanned}')
    check('deployed build_desired_state plans ZERO entries for a brother-only '
          'settings dir',
          rpt_b.entries == [], f'{len(rpt_b.entries)} entry/entries')
    brother_skips = (rpt_b.skipped_unknown_mcps.get(BROTHER_RAW, [])
                     + rpt_b.skipped_missing_resources.get(BROTHER_RAW, []))
    check('brother triggers no skipped-opt-in records (he has no opt-ins at all)',
          brother_skips == [], repr(brother_skips))

    # Positive control — same builder, same catalog, brother + optedin together.
    (settings_both / f'{brother_safe}.json').write_text(brother_src.read_text())
    (settings_both / f'{optedin_safe}.json').write_text(optedin_src.read_text())
    rpt_both = build_desired_state(settings_both, catalog_dir)
    check('positive control: builder scanned 2 users',
          rpt_both.users_scanned == 2, f'users_scanned={rpt_both.users_scanned}')
    check('positive control: catalog loaded with isolation blocks '
          '(>=2 entries)',
          rpt_both.catalog_entries >= 2,
          f'catalog_entries={rpt_both.catalog_entries}')

    def _entry_user(e) -> str | None:
        return getattr(e, 'user_safe_id', None)

    per_user_entries = [e for e in rpt_both.entries
                        if isinstance(e, (PerUserResourceEntry,
                                          PerUserContainerEntry,
                                          PerUserPerProjectContainerEntry))]
    optedin_entries = [e for e in per_user_entries
                       if _entry_user(e) == OPTEDIN_RAW]
    brother_entries = [e for e in per_user_entries
                       if _entry_user(e) in (OPTEDIN_RAW, BROTHER_RAW)
                       and _entry_user(e) == BROTHER_RAW]
    # A more robust brother check: NO entry references brother in raw OR safe form.
    brother_tainted = [
        e for e in rpt_both.entries
        if BROTHER_RAW in repr(e) or brother_safe in repr(e)
        or '198765432' in repr(e)
    ]
    print(f'positive-control entries: total={len(rpt_both.entries)} '
          f'per_user={len(per_user_entries)} optedin={len(optedin_entries)}')
    for e in rpt_both.entries:
        print(f'  desired entry: {e!r}')
    check('positive control: builder DOES plan per-user resources for the '
          'opted-in user (proves the builder is not a global no-op)',
          len(optedin_entries) >= 1, f'{len(optedin_entries)} optedin entries')
    check('positive control: every per-user entry belongs to the opted-in '
          'user, never brother',
          all(_entry_user(e) == OPTEDIN_RAW for e in per_user_entries)
          and not brother_entries,
          f'brother_entries={brother_entries}')
    check('positive control: brother appears in NO desired-state entry '
          '(raw id, safe id, or numeric id)',
          brother_tainted == [], f'{len(brother_tainted)} tainted')

    # ════════════════════════════════════════════════════════════════════════
    # G3 — Deployed category-A reconciler (RC3a) creates nothing for brother
    # ════════════════════════════════════════════════════════════════════════
    sentinel_rec = _RecordingSentinel()
    runtime_a = CategoryARuntime(
        vault_root=vault_root,
        palace_root=palace_root,
        sentinel_caller=sentinel_rec,
    )
    state_a = CategoryAExistingState()
    actions_brother_a = apply_category_a_actions([], state_a, runtime_a)
    create_kinds_a = {AKindA.CREATE_VAULT_DIR, AKindA.CREATE_PALACE_DIR,
                      AKindA.ENSURE_SENTINEL_PREFIX}
    a_creates_brother = [a for a in actions_brother_a if a.kind in create_kinds_a]
    check('category-A reconciler creates ZERO resources for an empty '
          '(brother) desired-state',
          a_creates_brother == [] and actions_brother_a == [],
          f'{len(actions_brother_a)} action(s)')
    check('no vault dir on disk for brother after the category-A pass',
          not (vault_root / f'{brother_safe}Default').exists())
    check('no palace dir on disk for brother after the category-A pass',
          not (palace_root / brother_safe).exists())
    check('Sentinel ensure_prefix was called ZERO times for brother '
          '(no sentinel project provisioned)',
          sentinel_rec.ensure_calls == [], repr(sentinel_rec.ensure_calls))

    # Positive control — the SAME deployed function DOES provision when a user
    # is opted in (vault dir + palace dir + sentinel prefix all materialise).
    state_a_pos = CategoryAExistingState()
    sentinel_pos = _RecordingSentinel()
    runtime_a_pos = CategoryARuntime(
        vault_root=vault_root,
        palace_root=palace_root,
        sentinel_caller=sentinel_pos,
    )
    desired_a_pos = [
        PerUserResourceEntry(mcp_name='obsidian', user_safe_id=optedin_safe,
                             resource_type='vault_dir'),
        PerUserResourceEntry(mcp_name='mempalace', user_safe_id=optedin_safe,
                             resource_type='sqlite_file'),
        PerUserResourceEntry(mcp_name='sentinel', user_safe_id=optedin_safe,
                             resource_type='sentinel_project_prefix'),
    ]
    actions_a_pos = apply_category_a_actions(desired_a_pos, state_a_pos,
                                             runtime_a_pos)
    a_creates_pos = [a for a in actions_a_pos
                     if a.kind in create_kinds_a and a.success]
    check('positive control: category-A reconciler provisions all 3 resources '
          'for the opted-in user',
          len(a_creates_pos) == 3, f'{len(a_creates_pos)} create(s)')
    check('positive control: opted-in vault dir materialised on disk',
          (vault_root / f'{optedin_safe}Default').exists())
    check('positive control: opted-in palace dir materialised on disk',
          (palace_root / optedin_safe).exists())
    check('positive control: Sentinel ensure_prefix called once for the '
          'opted-in user, never for brother',
          sentinel_pos.ensure_calls == [optedin_safe],
          repr(sentinel_pos.ensure_calls))
    check('category-A pass created NOTHING bearing brother\'s user_safe_id',
          not any(brother_safe in (a.target_path or '')
                  for a in actions_a_pos + actions_brother_a))

    # ════════════════════════════════════════════════════════════════════════
    # G4 — Deployed category-C reconciler (RC3c) creates no container for brother
    # ════════════════════════════════════════════════════════════════════════
    configs = default_category_c_configs(
        playwright_data_root=c_data_root / 'pw',
        marionette_data_root=c_data_root / 'mar',
    )
    runtime_c = CategoryCRuntime(mcp_configs=configs,
                                 docker_runner=_fake_docker_runner)
    state_c = CategoryCExistingState()
    actions_brother_c = apply_category_c_actions([], state_c, runtime_c)
    c_creates_brother = [a for a in actions_brother_c
                         if a.kind == AKindC.CREATE_C_CONTAINER]
    check('category-C reconciler creates ZERO containers for an empty '
          '(brother) desired-state',
          c_creates_brother == [] and actions_brother_c == [],
          f'{len(actions_brother_c)} action(s)')
    check('category-C existing-state holds no container for brother',
          not any(brother_safe in name
                  for name in state_c.existing_containers),
          repr(list(state_c.existing_containers)))

    # Positive control — a desired category-C entry for the opted-in user DOES
    # plan a container (fake docker runner — no real daemon touched).
    state_c_pos = CategoryCExistingState()
    runtime_c_pos = CategoryCRuntime(mcp_configs=default_category_c_configs(
        playwright_data_root=c_data_root / 'pw-pos',
        marionette_data_root=c_data_root / 'mar-pos',
    ), docker_runner=_fake_docker_runner)
    desired_c_pos = [PerUserContainerEntry(mcp_name='playwright',
                                           user_safe_id=optedin_safe,
                                           resource_type='container_per_user')]
    actions_c_pos = apply_category_c_actions(desired_c_pos, state_c_pos,
                                             runtime_c_pos)
    c_creates_pos = [a for a in actions_c_pos
                     if a.kind == AKindC.CREATE_C_CONTAINER and a.success]
    check('positive control: category-C reconciler plans 1 container for the '
          'opted-in user',
          len(c_creates_pos) == 1, f'{len(c_creates_pos)} create(s)')
    if c_creates_pos:
        cname = c_creates_pos[0].container_name or ''
        check('positive control: the container is named for the opted-in '
              'user, NOT brother',
              optedin_safe in cname and brother_safe not in cname, cname)
    check('category-C pass created NO container bearing brother\'s user_safe_id',
          not any(brother_safe in (a.container_name or '')
                  for a in actions_c_pos + actions_brother_c))

    # ════════════════════════════════════════════════════════════════════════
    # G5 — Live deployed server has ZERO real footprint for brother [VERIFY]
    # ════════════════════════════════════════════════════════════════════════
    ps = _docker('ps', '--all', '--format', '{{.Names}}', timeout=30)
    check('docker ps reachable from inside openhands-app', ps.returncode == 0,
          (ps.stderr or '').strip()[:120])
    all_containers = [n.strip() for n in (ps.stdout or '').splitlines()
                      if n.strip()]
    brother_containers = [n for n in all_containers
                          if brother_safe in n or '198765432' in n]
    print(f'live containers scanned: {len(all_containers)}')
    check('live deployed server runs NO oh-mcp-* container for brother',
          brother_containers == [], repr(brother_containers))
    # Best-effort live filesystem scan of the per-user palace + vault roots.
    fs_hits: list[str] = []
    for root in ('/data/mempalace', '/data/playwright', '/data/marionette',
                 '/mnt/c/Users/MVRAdmin/Documents/Obsidian', '/vaults'):
        rp = Path(root)
        if not rp.is_dir():
            continue
        try:
            for child in rp.iterdir():
                if brother_safe in child.name or '198765432' in child.name:
                    fs_hits.append(str(child))
        except OSError:
            continue
    check('live deployed server has NO vault/palace/marionette dir for brother',
          fs_hits == [], repr(fs_hits))

    return _finish()


def _finish() -> int:
    passed = sum(1 for _, ok, _ in _RESULTS if ok)
    total = len(_RESULTS)
    print()
    print(f'=== T-AP2-TEST4 result: {passed}/{total} assertions passed ===')
    if passed == total and total > 0:
        print('T-AP2-TEST4 GREEN')
        return 0
    print('T-AP2-TEST4 RED')
    for name, ok, detail in _RESULTS:
        if not ok:
            print(f'  FAILED: {name} — {detail}')
    return 1


if __name__ == '__main__':
    raise SystemExit(main())
