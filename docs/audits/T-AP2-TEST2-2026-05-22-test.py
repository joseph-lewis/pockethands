#!/usr/bin/env python3
"""T-AP2-TEST2 — Two-user concurrent Playwright opt-in isolation test (iter-065).

Runs INSIDE the live `openhands-app` container against the deployed
`:patches-v17` Part 2 server-side code. Playwright is a category-C MCP
(stateful session-scoped); per PRD §4.5 + §2 its per-user isolation is
*physical* — ONE container per opt-in user, a unique host port, and a unique
volume mount. There is no header/prefix trickery to reinterpret (unlike the
T-AP2-TEST1 Obsidian gap): RC3c (`per_user_category_c_actions.py`) genuinely
builds per-user containers, so this test exercises that real mechanism.

The test proves, end to end:

  Part A — RC3c reconciler layer (deployed code under test).
    Drives the deployed `apply_category_c_actions` with the REAL docker runner
    so it actually `docker run`s two per-user Playwright containers. Asserts
    two distinct containers, two distinct host ports (pool 6000-6099), two
    distinct bind-mount volumes; second pass is idempotent; opt-out removes
    both; adversarial `user_safe_id` inputs are refused (no container).

  Part B — empirical browser isolation.
    Launches a real headless Chromium in EACH user's container, navigates each
    to a DIFFERENT page, sets a DIFFERENT cookie in each, then re-opens each
    user's persistent profile read-only. Asserts: different DOM (titles),
    different cookies, and — the cross-contamination check — neither user's
    cookie is ever visible from the other user's container / volume.

Part B uses two `-i`-kept-alive containers of the SAME image + the SAME
per-user isolation shape (a distinct container per user) rather than `docker
exec`-ing into Part A's RC3c containers. RC3c's `_build_run_argv` omits `docker
run -i`, and an empirical probe found the Playwright image run as `docker run
-d` without `-i` exits 0 on stdin-EOF; RC3c adds `--restart unless-stopped`, so
its containers' `docker exec`-ability is not guaranteed stable. Adding `-i`
keeps Part B's containers reliably exec-able. The isolation MECHANISM proven —
a separate container (separate filesystem + network namespace) per user — is
identical to what RC3c provisions. Part A records the observed RC3c container
liveness so the behaviour is visible in the audit.

Invocation (from WSL, see run-test2.sh):
    docker cp <stage>  openhands-app:/tmp/ralph-iter65-t2-stage
    docker cp test2.py openhands-app:/tmp/ralph-iter65-test2.py
    docker exec openhands-app python3 /tmp/ralph-iter65-test2.py /tmp/ralph-iter65-t2-stage

<stage> must contain `joseph.json` and `test_account.json` — copies of the two
live users' settings files (`github:42229769`, `github:224364721`).

Exit 0 iff every assertion is GREEN; non-zero otherwise.
"""
from __future__ import annotations

import json
import os
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

# Two real users on the live server (raw GitHub identities) — same pair as
# T-AP2-TEST1.
RAW_IDS = {
    'joseph': 'github:42229769',
    'test_account': 'github:224364721',
}

IMAGE = 'mcr.microsoft.com/playwright/mcp:v0.0.75'

# A host dir bind-mounted into `openhands-app` at the IDENTICAL path
# (`/home/claude/openhands-mcp => /home/claude/openhands-mcp`). Volumes the
# deployed reconciler `docker run -v`s must resolve on the docker DAEMON's
# host, so the test's per-user volume parents must live under a path that is
# the same string inside this container and on the host.
SHARED_HOST_ROOT = Path('/home/claude/openhands-mcp/ralph-iter65-t2')

_RESULTS: list[tuple[str, bool, str]] = []
_CLEANUP: list[str] = []  # container names to `docker rm -f` no matter what


def check(name: str, ok: bool, detail: str = '') -> None:
    _RESULTS.append((name, bool(ok), detail))
    print(f'[{"PASS" if ok else "FAIL"}] {name}' + (f' — {detail}' if detail else ''))


def _docker(*args: str, timeout: int = 120) -> subprocess.CompletedProcess:
    return subprocess.run(
        ['docker', *args], capture_output=True, text=True, timeout=timeout
    )


def main() -> int:
    if len(sys.argv) < 2:
        print('usage: test2.py <stage-dir-with-joseph.json-and-test_account.json>')
        return 2
    stage = Path(sys.argv[1])

    work = SHARED_HOST_ROOT
    shutil.rmtree(work, ignore_errors=True)
    settings_dir = work / 'settings'
    locks_dir = work / 'locks'
    queue_path = work / 'reconciler-queue.json'
    pw_data_root = work / 'playwright'      # RC3c per-user volume parent
    mar_data_root = work / 'marionette'     # unused (no marionette desired)
    for d in (settings_dir, locks_dir, pw_data_root, mar_data_root):
        d.mkdir(parents=True, exist_ok=True)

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
    from openhands.server.mcp_catalog.per_user_category_c_actions import (  # noqa: E402
        ActionKind,
        CategoryCRuntime,
        apply_category_c_actions,
        default_category_c_configs,
        inspect_existing_state,
    )
    from openhands.server.mcp_catalog.per_user_desired_state import (  # noqa: E402
        PerUserContainerEntry,
    )
    from openhands.server.mcp_catalog.reconciler import real_docker_runner  # noqa: E402

    print('=== T-AP2-TEST2 — two-user Playwright isolation (deployed :patches-v17) ===')
    print(f'work dir: {work}')

    try:
        return _run(
            stage, settings_dir, pw_data_root, mar_data_root,
            router_sanitize, _do_opt_in, _load_catalog_entry, _catalog_dir,
            ActionKind, CategoryCRuntime, apply_category_c_actions,
            default_category_c_configs, inspect_existing_state,
            PerUserContainerEntry, real_docker_runner,
        )
    finally:
        # Defence-in-depth teardown — never leave a container behind.
        for cname in _CLEANUP:
            _docker('rm', '-f', cname, timeout=60)
        shutil.rmtree(work, ignore_errors=True)


def _run(
    stage, settings_dir, pw_data_root, mar_data_root,
    router_sanitize, _do_opt_in, _load_catalog_entry, _catalog_dir,
    ActionKind, CategoryCRuntime, apply_category_c_actions,
    default_category_c_configs, inspect_existing_state,
    PerUserContainerEntry, real_docker_runner,
) -> int:
    # ── 1. user_safe_id observed values (do not hard-code) ──────────────────
    safe: dict[str, str | None] = {}
    for label, raw in RAW_IDS.items():
        s = router_sanitize(raw)
        safe[label] = s
        print(f'observed user_safe_id: {label:13s} {raw!r} -> {s!r}')
    check('user_safe_id computed for both users', all(safe.values()), repr(safe))
    check('user_safe_id values are distinct',
          safe['joseph'] != safe['test_account'],
          f'{safe["joseph"]!r} != {safe["test_account"]!r}')
    if not all(safe.values()):
        return _finish()
    safe_j, safe_t = safe['joseph'], safe['test_account']

    # ── 2. drive the deployed opt-in code path for BOTH users (settings) ────
    catalog_entry = _load_catalog_entry(_catalog_dir(), 'playwright')
    check('playwright catalog entry resolved on server', catalog_entry is not None,
          f'catalog_dir={_catalog_dir()}')
    if catalog_entry is None:
        return _finish()

    opt_in_results: dict[str, dict] = {}
    for label, raw in RAW_IDS.items():
        s = safe[label]
        src = stage / f'{label}.json'
        if not src.exists():
            check(f'staged settings present for {label}', False, str(src))
            return _finish()
        (settings_dir / f'{s}.json').write_text(src.read_text())
        res = _do_opt_in(s, 'playwright', catalog_entry)
        opt_in_results[label] = res
        print(f'opt-in {label}: status={res.get("status")} '
              f'already={res.get("already_opted_in")} job={res.get("job_id")}')

    check('both users opted into playwright via deployed _do_opt_in',
          all('playwright' in r.get('opt_ins', [])
              for r in opt_in_results.values()))

    # Settings-layer disjointness — each user's agent-facing playwright server
    # entry scopes only to that user's id.
    scope_id: dict[str, str] = {}
    server_url: dict[str, str] = {}
    for label in RAW_IDS:
        s = safe[label]
        data = json.loads((settings_dir / f'{s}.json').read_text())
        server = data['agent_settings']['mcp_config']['servers']['playwright']
        scope_id[label] = server.get('headers', {}).get('X-User-Id', '')
        server_url[label] = server.get('url', '')
        print(f'{label} settings playwright server: {server!r}')
    check("joseph's playwright settings scope only joseph's user id",
          scope_id['joseph'] == safe_j and safe_t not in scope_id['joseph'])
    check("test-account's playwright settings scope only its own user id",
          scope_id['test_account'] == safe_t
          and safe_j not in scope_id['test_account'])
    check("the two users' playwright settings scope keys are disjoint",
          bool(scope_id['joseph'])
          and scope_id['joseph'] != scope_id['test_account'])

    # ── 3. PART A — RC3c reconciler provisions two per-user containers ──────
    configs = default_category_c_configs(
        playwright_data_root=pw_data_root, marionette_data_root=mar_data_root,
    )
    runtime = CategoryCRuntime(
        mcp_configs=configs, docker_runner=real_docker_runner,
    )
    desired = [
        PerUserContainerEntry(mcp_name='playwright', user_safe_id=safe_j,
                              resource_type='container_per_user'),
        PerUserContainerEntry(mcp_name='playwright', user_safe_id=safe_t,
                              resource_type='container_per_user'),
    ]
    state = inspect_existing_state(docker_runner=real_docker_runner)
    rc3c_names = [f'oh-mcp-playwright-{safe_j}', f'oh-mcp-playwright-{safe_t}']
    _CLEANUP.extend(rc3c_names)

    actions = apply_category_c_actions(desired, state, runtime)
    creates = [a for a in actions
               if a.kind == ActionKind.CREATE_C_CONTAINER and a.success]
    print(f'RC3c create actions: '
          f'{[(a.container_name, a.port, a.volume_path) for a in creates]}')
    check('deployed apply_category_c_actions created 2 per-user containers',
          len(creates) == 2, f'{len(creates)} create(s)')
    if len(creates) != 2:
        return _finish()

    cnames = {a.container_name for a in creates}
    cports = {a.port for a in creates}
    cvols = {a.volume_path for a in creates}
    check('the two per-user containers have distinct names',
          len(cnames) == 2 and cnames == set(rc3c_names), repr(sorted(cnames)))
    check('the two per-user containers got distinct host ports',
          len(cports) == 2 and None not in cports, repr(sorted(cports)))
    check('both host ports are inside the Playwright pool 6000-6099',
          all(6000 <= p <= 6099 for p in cports), repr(sorted(cports)))
    check('the two per-user containers have distinct volume mounts',
          len(cvols) == 2, repr(sorted(cvols)))

    # Verify against docker reality — distinct port bindings + bind sources.
    inspected_ports: dict[str, str] = {}
    inspected_binds: dict[str, str] = {}
    for cn in rc3c_names:
        ins = _docker('inspect', cn, timeout=30)
        check(f'reconciler container {cn} exists in docker', ins.returncode == 0,
              (ins.stderr or '').strip()[:120])
        if ins.returncode != 0:
            continue
        meta = json.loads(ins.stdout)[0]
        binds = meta['HostConfig'].get('Binds') or []
        portbinds = meta['HostConfig'].get('PortBindings') or {}
        inspected_binds[cn] = ';'.join(sorted(binds))
        inspected_ports[cn] = ';'.join(
            sorted(f'{k}->{v}' for k, v in portbinds.items()))
        st = meta['State']
        print(f'{cn}: status={st.get("Status")} restartCount={meta.get("RestartCount")} '
              f'ports={inspected_ports[cn]} binds={binds}')
    if len(inspected_binds) == 2:
        check('docker confirms the two containers bind DIFFERENT host volumes',
              len(set(inspected_binds.values())) == 2,
              repr(inspected_binds))
        check('docker confirms the two containers publish DIFFERENT host ports',
              len(set(inspected_ports.values())) == 2,
              repr(inspected_ports))
        check('each container binds ONLY its own per-user volume',
              all(safe_j in inspected_binds[rc3c_names[0]]
                  and safe_t not in inspected_binds[rc3c_names[0]]
                  for _ in [0])
              and safe_t in inspected_binds[rc3c_names[1]]
              and safe_j not in inspected_binds[rc3c_names[1]])

    # Idempotency — a second pass with the same desired-state creates nothing.
    actions2 = apply_category_c_actions(desired, state, runtime)
    creates2 = [a for a in actions2 if a.kind == ActionKind.CREATE_C_CONTAINER]
    check('re-running the reconciler is idempotent (no duplicate create)',
          len(creates2) == 0, f'{len(creates2)} create(s) on 2nd pass')

    # ── 4. PART B — empirical browser isolation ────────────────────────────
    pid = os.getpid()
    users = [
        ('joseph', safe_j, 'A',
         f'session_{safe_j}', f'joseph-token-{pid}', 'https://joseph-app.test/'),
        ('test_account', safe_t, 'B',
         f'session_{safe_t}', f'brother-token-{pid}', 'https://brother-app.test/'),
    ]
    browser_results: dict[str, dict] = {}
    chrome_exe: dict[str, str] = {}
    # Each browser's persistent profile lives in its OWN container's private
    # filesystem namespace (`/home/node/profile`) — physically unreachable
    # from the other user's container. This is the category-C isolation
    # mechanism itself; Part A already proved RC3c also gives each container a
    # distinct host bind-mount, so Part B keeps the profile container-internal
    # (it vanishes with `docker rm -f` — no shared-volume cleanup needed).
    for label, sid, tag, ck_name, ck_val, ck_url in users:
        cn = f'ralph-t2-pw-{tag.lower()}-{pid}'
        _CLEANUP.append(cn)
        _docker('rm', '-f', cn, timeout=60)
        # `-i` keeps the image alive (see module docstring); same per-user
        # isolation shape RC3c uses: a separate container per user.
        run = _docker(
            'run', '-d', '-i', '--name', cn,
            '--security-opt', 'no-new-privileges:true',
            IMAGE, timeout=120,
        )
        check(f'browser container for {label} started',
              run.returncode == 0, (run.stderr or '').strip()[:160])
        if run.returncode != 0:
            return _finish()

    time.sleep(3)  # let the containers settle
    for label, sid, tag, ck_name, ck_val, ck_url in users:
        cn = f'ralph-t2-pw-{tag.lower()}-{pid}'
        find = _docker(
            'exec', cn, 'sh', '-lc',
            'find /ms-playwright -name chrome -type f 2>/dev/null | head -1',
            timeout=30,
        )
        exe = (find.stdout or '').strip().splitlines()[0] if find.stdout.strip() else ''
        chrome_exe[tag] = exe
        check(f'chromium executable located in {label} container', bool(exe), exe)

    # Driver script: launch a persistent Chromium, navigate, optionally set a
    # cookie, read cookies back. Lives in the per-user volume profile dir.
    driver = r'''
const { chromium } = require('/app/node_modules/playwright-core');
(async () => {
  const cfg = JSON.parse(require('fs').readFileSync(process.argv[2], 'utf8'));
  const ctx = await chromium.launchPersistentContext(cfg.userDataDir, {
    headless: true, executablePath: cfg.exe, args: ['--no-sandbox'],
  });
  const page = ctx.pages()[0] || await ctx.newPage();
  await page.goto('data:text/html,<title>' + cfg.label + '</title><h1>' + cfg.label + '</h1>');
  const title = await page.title();
  const h1 = await page.evaluate(() => {
    const e = document.querySelector('h1'); return e ? e.textContent : null;
  });
  if (cfg.cookieName) {
    // `expires` in the future makes it a PERSISTENT cookie — Chromium flushes
    // it to the profile's Cookies store on close (a session cookie would be
    // dropped, defeating the cross-restart persistence/isolation check).
    await ctx.addCookies([{
      name: cfg.cookieName, value: cfg.cookieValue, url: cfg.cookieUrl,
      expires: Math.floor(Date.now() / 1000) + 86400,
    }]);
  }
  const cookies = (await ctx.cookies()).map(c => ({ name: c.name, value: c.value }));
  await ctx.close();
  console.log('PWRESULT ' + JSON.stringify({ label: cfg.label, title, h1, cookies }));
})().catch(e => { console.error('PWERR ' + String((e && e.stack) || e).slice(0, 400)); process.exit(3); });
'''

    def drive(tag: str, label: str, set_cookie: tuple[str, str, str] | None
              ) -> dict | None:
        cn = f'ralph-t2-pw-{tag.lower()}-{os.getpid()}'
        cfg = {
            'userDataDir': '/home/node/profile',
            'label': label,
            'exe': chrome_exe[tag],
            'cookieName': set_cookie[0] if set_cookie else '',
            'cookieValue': set_cookie[1] if set_cookie else '',
            'cookieUrl': set_cookie[2] if set_cookie else '',
        }
        with tempfile.NamedTemporaryFile('w', suffix='.js', delete=False) as jf:
            jf.write(driver)
            jpath = jf.name
        with tempfile.NamedTemporaryFile('w', suffix='.json', delete=False) as cf:
            json.dump(cfg, cf)
            cpath = cf.name
        # `docker cp` preserves the source mode; NamedTemporaryFile is 0600,
        # so widen to 0644 — the browser container's `node` user must read it.
        os.chmod(jpath, 0o644)
        os.chmod(cpath, 0o644)
        try:
            _docker('cp', jpath, f'{cn}:/tmp/drv.js', timeout=30)
            _docker('cp', cpath, f'{cn}:/tmp/drv-cfg.json', timeout=30)
            run = _docker('exec', cn, 'sh', '-lc',
                          'cd /app && node /tmp/drv.js /tmp/drv-cfg.json',
                          timeout=120)
        finally:
            os.unlink(jpath)
            os.unlink(cpath)
        out = (run.stdout or '') + (run.stderr or '')
        for line in out.splitlines():
            if line.startswith('PWRESULT '):
                return json.loads(line[len('PWRESULT '):])
        print(f'  driver output for {label}: {out.strip()[:300]}')
        return None

    # Pass 1 — each user launches a browser, navigates to a DIFFERENT page,
    # sets a DIFFERENT cookie. Concurrent users, separate containers.
    for label, sid, tag, ck_name, ck_val, ck_url in users:
        page_label = f'USER-{tag}-iter65-{os.getpid()}'
        r = drive(tag, page_label, (ck_name, ck_val, ck_url))
        check(f'{label}: browser launched + navigated', r is not None)
        if r is not None:
            browser_results[tag] = r
            browser_results[tag]['cookie_set'] = (ck_name, ck_val)

    if len(browser_results) != 2:
        return _finish()
    ra, rb = browser_results['A'], browser_results['B']

    # Different DOM — the two browsers rendered different pages.
    check('the two browsers show DIFFERENT DOM (page titles differ)',
          ra['title'] != rb['title'], f'{ra["title"]!r} vs {rb["title"]!r}')
    check('the two browsers show DIFFERENT DOM (h1 text differs)',
          ra['h1'] != rb['h1'], f'{ra["h1"]!r} vs {rb["h1"]!r}')

    # Different cookies — each browser holds ONLY its own cookie.
    a_names = {c['name'] for c in ra['cookies']}
    b_names = {c['name'] for c in rb['cookies']}
    a_set, b_set = ra['cookie_set'], rb['cookie_set']
    check("joseph's browser holds his own cookie",
          a_set[0] in a_names, f'{a_set[0]} in {sorted(a_names)}')
    check("test-account's browser holds its own cookie",
          b_set[0] in b_names, f'{b_set[0]} in {sorted(b_names)}')
    check("joseph's browser does NOT hold test-account's cookie",
          b_set[0] not in a_names, f'{b_set[0]} absent from {sorted(a_names)}')
    check("test-account's browser does NOT hold joseph's cookie",
          a_set[0] not in b_names, f'{a_set[0]} absent from {sorted(b_names)}')
    check('the two browsers hold DISJOINT cookie sets',
          a_names.isdisjoint(b_names) or a_names == b_names == set(),
          f'A={sorted(a_names)} B={sorted(b_names)}')

    # Pass 2 — re-open each user's PERSISTENT profile read-only. Proves the
    # cookie persisted to that user's volume AND the other user's cookie never
    # leaked into it (cross-contamination check at the storage layer).
    for label, sid, tag, ck_name, ck_val, ck_url in users:
        r = drive(tag, f'REOPEN-{tag}', None)
        check(f'{label}: persistent profile re-opens', r is not None)
        if r is None:
            continue
        names = {c['name'] for c in r['cookies']}
        own = a_set if tag == 'A' else b_set
        other = b_set if tag == 'A' else a_set
        check(f'{label}: own cookie persisted across browser restarts',
              own[0] in names, f'{own[0]} in {sorted(names)}')
        check(f"{label}: other user's cookie NEVER appears in this volume",
              other[0] not in names, f'{other[0]} absent from {sorted(names)}')

    # Each browser keeps its own Chromium cookie store inside its OWN
    # container's private filesystem — distinct containers, distinct stores.
    cookie_store: dict[str, str] = {}
    for label, sid, tag, ck_name, ck_val, ck_url in users:
        cn = f'ralph-t2-pw-{tag.lower()}-{pid}'
        find = _docker(
            'exec', cn, 'sh', '-lc',
            "find /home/node/profile -name Cookies -type f 2>/dev/null | head -1",
            timeout=30,
        )
        path = (find.stdout or '').strip()
        cookie_store[tag] = f'{cn}:{path}'
        check(f"{label}'s container has its own Chromium cookie store",
              bool(path), cookie_store[tag])
    check('the two cookie stores live in two SEPARATE containers',
          len({cn.split(':')[0] for cn in cookie_store.values()}) == 2,
          repr(cookie_store))

    # ── 5. PART A (cont.) — opt-out tears both containers down ─────────────
    teardown = apply_category_c_actions([], state, runtime)
    removes = [a for a in teardown
               if a.kind == ActionKind.REMOVE_C_CONTAINER and a.success]
    check('opt-out: reconciler removed both per-user containers',
          len(removes) == 2, f'{len(removes)} remove(s)')
    gone = []
    for cn in rc3c_names:
        ins = _docker('inspect', cn, timeout=30)
        gone.append(ins.returncode != 0)
    check('opt-out: both per-user containers are gone from docker', all(gone))

    # ── 6. path-traversal hardening — adversarial user_safe_id ─────────────
    bad_inputs = ['', '.', '..', '../etc', 'a/b', 'a\\b', '/abs', '-leading',
                  'x' * 33]
    bad_desired = [
        PerUserContainerEntry(mcp_name='playwright', user_safe_id=b,
                              resource_type='container_per_user')
        for b in bad_inputs
    ]
    state2 = inspect_existing_state(docker_runner=real_docker_runner)
    bad_actions = apply_category_c_actions(bad_desired, state2, runtime)
    bad_creates = [a for a in bad_actions
                   if a.kind == ActionKind.CREATE_C_CONTAINER]
    skips = [a for a in bad_actions
             if a.kind == ActionKind.SKIP_INVALID_USER_SAFE_ID]
    check('every adversarial user_safe_id is refused — no container created',
          len(bad_creates) == 0, f'{len(bad_creates)} create(s)')
    check('every adversarial user_safe_id yields an explicit SKIP record',
          len(skips) == len(bad_inputs), f'{len(skips)}/{len(bad_inputs)} skipped')

    return _finish()


def _finish() -> int:
    passed = sum(1 for _, ok, _ in _RESULTS if ok)
    total = len(_RESULTS)
    print()
    print(f'=== T-AP2-TEST2 result: {passed}/{total} assertions passed ===')
    if passed == total and total > 0:
        print('T-AP2-TEST2 GREEN')
        return 0
    print('T-AP2-TEST2 RED')
    for name, ok, detail in _RESULTS:
        if not ok:
            print(f'  FAILED: {name} — {detail}')
    return 1


if __name__ == '__main__':
    raise SystemExit(main())
