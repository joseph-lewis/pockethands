#!/usr/bin/env python3
"""T-AP2-TEST3 -- Part A: two-user Marionette reconciler-provisioning test (iter-067).

Runs INSIDE the live `openhands-app` container against the deployed
`:patches-v17` Part 2 server-side code (`docker cp` + `docker exec`, the same
harness shape as T-AP2-TEST1/TEST2).

Marionette is a category-C MCP. Per `catalog/marionette.yml` its
per-user-distinguishing resource is `per_user_resource.type: emulator_avd` --
a dedicated Android AVD / emulator on the Windows host, one per opt-in user.
The EMPIRICAL proof that two users get two genuinely independent emulators is
the companion `T-AP2-TEST3-2026-05-22-test.ps1` (Part B) -- it boots two real
emulators on WS2022 and proves different device IDs + pixel-diff.

THIS file (Part A) proves the deployed reconciler -- `apply_category_c_actions`
in `per_user_category_c_actions.py` (T-AP2-RC3c) -- correctly PLANS the
two-user Marionette opt-in: two distinct containers, two distinct host ports
from the Marionette pool (6100-6199), two distinct per-user AVDs cloned via the
windows-bridge seam, and a distinct `DEVICE=emulator-<port>` threaded into each
container env. It uses recording fakes for the docker runner and the
windows-bridge -- the same DI seams the deployed RC3c unit test uses -- because
the `oh-mcp-marionette` image is `built-locally` (not present server-side) and
the windows-bridge is not run as a live daemon; building/deploying that whole
stack is the un-commissioned T-AP2-FINAL deploy work. The marionette-specific
ISOLATION resource (the emulator) is proven for real by Part B.

The two users are the same real pair as TEST1/TEST2 -- their `user_safe_id`
values are derived (not hard-coded) from the raw `github:<id>` identities via
the deployed `_sanitize_user_safe_id`.

Exit 0 iff every assertion is GREEN; non-zero otherwise.
"""
from __future__ import annotations

import sys
import tempfile
from pathlib import Path

RAW_IDS = {
    'joseph': 'github:42229769',
    'test_account': 'github:224364721',
}

_RESULTS: list[tuple[str, bool, str]] = []


def check(name: str, ok: bool, detail: str = '') -> None:
    _RESULTS.append((name, bool(ok), detail))
    print(f'[{"PASS" if ok else "FAIL"}] {name}' + (f' -- {detail}' if detail else ''))


def main() -> int:
    sys.path.insert(0, '/app')

    # -- import the DEPLOYED :patches-v17 Part 2 modules ----------------------
    from openhands.server.mcp_opt_ins.router import (  # noqa: E402
        _sanitize_user_safe_id as router_sanitize,
    )
    from openhands.server.mcp_catalog.per_user_category_c_actions import (  # noqa: E402
        ActionKind,
        AvdInfo,
        CategoryCExistingState,
        CategoryCRuntime,
        apply_category_c_actions,
        default_category_c_configs,
    )
    from openhands.server.mcp_catalog.per_user_desired_state import (  # noqa: E402
        PerUserContainerEntry,
    )
    from openhands.server.mcp_catalog.reconciler import CompletedRun  # noqa: E402

    print('=== T-AP2-TEST3 Part A -- Marionette reconciler provisioning '
          '(deployed :patches-v17) ===')

    # ---- recording fakes (same DI seams as the deployed RC3c unit test) ----
    class FakeDocker:
        """Records every docker shell-out; answers rc=0 for run/rm/ps."""

        def __init__(self) -> None:
            self.calls: list[list[str]] = []

        def __call__(self, argv, *, cwd=None, timeout=None):
            self.calls.append(list(argv))
            sub = argv[1] if len(argv) > 1 else ''
            if sub == 'ps':
                return CompletedRun(0, stdout='')
            return CompletedRun(0)

        def runs(self):
            return [c for c in self.calls if len(c) > 1 and c[1] == 'run']

        def rms(self):
            return [c for c in self.calls if len(c) > 1 and c[1] == 'rm']

    class FakeWindowsBridge:
        """Records per-user AVD clone/delete; hands back deterministic AvdInfo
        (even adb ports 5554, 5556, ... in first-seen order, per PRD §4.6)."""

        def __init__(self) -> None:
            self.cloned: list[str] = []
            self.deleted: list[str] = []
            self._ports: dict[str, int] = {}

        def clone_avd(self, user_safe_id: str) -> AvdInfo:
            self.cloned.append(user_safe_id)
            if user_safe_id not in self._ports:
                self._ports[user_safe_id] = 5554 + 2 * len(self._ports)
            return AvdInfo(
                avd_name=f'AVD_{user_safe_id}_Pixel6API34',
                adb_port=self._ports[user_safe_id],
            )

        def delete_avd(self, user_safe_id: str) -> None:
            self.deleted.append(user_safe_id)

    def _argv_value(argv, flag):
        for i, tok in enumerate(argv):
            if tok == flag and i + 1 < len(argv):
                return argv[i + 1]
        return None

    def _env_values(argv):
        return [argv[i + 1] for i, tok in enumerate(argv)
                if tok == '-e' and i + 1 < len(argv)]

    # ---- 1. derive the two real users' user_safe_id (do NOT hard-code) -----
    safe: dict[str, str | None] = {}
    for label, raw in RAW_IDS.items():
        s = router_sanitize(raw)
        safe[label] = s
        print(f'observed user_safe_id: {label:13s} {raw!r} -> {s!r}')
    check('user_safe_id derived for both users', all(safe.values()), repr(safe))
    check('user_safe_id values are distinct',
          safe['joseph'] != safe['test_account'],
          f'{safe["joseph"]!r} != {safe["test_account"]!r}')
    if not all(safe.values()):
        return _finish()
    sj, st = safe['joseph'], safe['test_account']

    with tempfile.TemporaryDirectory(prefix='ralph-t3-') as td:
        tmp = Path(td)
        pw_root = tmp / 'playwright'
        mar_root = tmp / 'marionette'
        pw_root.mkdir()
        mar_root.mkdir()

        def fresh_runtime(docker, bridge):
            return CategoryCRuntime(
                mcp_configs=default_category_c_configs(
                    playwright_data_root=pw_root,
                    marionette_data_root=mar_root,
                ),
                docker_runner=docker,
                windows_bridge=bridge,
            )

        # ---- GROUP A1: two-user concurrent Marionette provisioning ---------
        print('--- GROUP A1: two-user Marionette provisioning ---')
        docker = FakeDocker()
        bridge = FakeWindowsBridge()
        runtime = fresh_runtime(docker, bridge)
        state = CategoryCExistingState()
        desired = [
            PerUserContainerEntry('marionette', sj, 'emulator_avd'),
            PerUserContainerEntry('marionette', st, 'emulator_avd'),
        ]
        actions = apply_category_c_actions(desired, state, runtime)

        creates = [a for a in actions
                   if a.kind == ActionKind.CREATE_C_CONTAINER
                   and a.mcp_name == 'marionette']
        check('reconciler created exactly 2 Marionette containers',
              len(creates) == 2, f'{len(creates)} create action(s)')
        check('both Marionette create actions succeeded',
              all(a.success for a in creates),
              '; '.join(f'{a.user_safe_id}:{a.error}' for a in creates
                        if not a.success) or 'all ok')

        by_user = {a.user_safe_id: a for a in creates}
        check('a create action exists for each real user',
              sj in by_user and st in by_user, repr(sorted(by_user)))
        if sj not in by_user or st not in by_user:
            return _finish()
        cj, ct = by_user[sj], by_user[st]

        # distinct containers
        check('the two Marionette container names are distinct',
              cj.container_name != ct.container_name,
              f'{cj.container_name} != {ct.container_name}')
        check("joseph's container is oh-mcp-marionette-<joseph>",
              cj.container_name == f'oh-mcp-marionette-{sj}', cj.container_name)
        check("test-account's container is oh-mcp-marionette-<test>",
              ct.container_name == f'oh-mcp-marionette-{st}', ct.container_name)

        # distinct ports, both in the Marionette pool 6100-6199
        check('the two host ports are distinct', cj.port != ct.port,
              f'{cj.port} != {ct.port}')
        check("joseph's port is in the Marionette pool 6100-6199",
              cj.port is not None and 6100 <= cj.port <= 6199, str(cj.port))
        check("test-account's port is in the Marionette pool 6100-6199",
              ct.port is not None and 6100 <= ct.port <= 6199, str(ct.port))

        # distinct per-user AVDs cloned via the windows-bridge
        check('the windows-bridge cloned an AVD for each user (2 clones)',
              sorted(bridge.cloned) == sorted([sj, st]), repr(bridge.cloned))
        check('the two per-user AVD names are distinct',
              cj.avd_name != ct.avd_name, f'{cj.avd_name} != {ct.avd_name}')
        check("joseph's AVD is AVD_<joseph>_Pixel6API34",
              cj.avd_name == f'AVD_{sj}_Pixel6API34', str(cj.avd_name))
        check("test-account's AVD is AVD_<test>_Pixel6API34",
              ct.avd_name == f'AVD_{st}_Pixel6API34', str(ct.avd_name))

        # distinct volumes
        check('the two per-user volume dirs are distinct',
              cj.volume_path != ct.volume_path,
              f'{cj.volume_path} != {ct.volume_path}')

        # distinct DEVICE=emulator-<port> env threaded into each container
        run_by_name = {_argv_value(r, '--name'): r for r in docker.runs()}
        envs_j = _env_values(run_by_name.get(cj.container_name, []))
        envs_t = _env_values(run_by_name.get(ct.container_name, []))
        dev_j = next((e for e in envs_j if e.startswith('DEVICE=')), None)
        dev_t = next((e for e in envs_t if e.startswith('DEVICE=')), None)
        print(f'joseph container env DEVICE: {dev_j!r}')
        print(f'test-account container env DEVICE: {dev_t!r}')
        check('each Marionette container gets a DEVICE=emulator-<port> env',
              dev_j is not None and dev_t is not None, f'{dev_j} / {dev_t}')
        check('the two containers address DIFFERENT emulators (DEVICE env)',
              dev_j is not None and dev_t is not None and dev_j != dev_t,
              f'{dev_j} != {dev_t}')

        # ---- GROUP A2: idempotency -----------------------------------------
        print('--- GROUP A2: idempotency ---')
        docker2 = FakeDocker()
        bridge2 = FakeWindowsBridge()
        # carry over the now-existing containers into a fresh runtime/state
        runtime2 = fresh_runtime(docker2, bridge2)
        actions2 = apply_category_c_actions(desired, state, runtime2)
        creates2 = [a for a in actions2
                    if a.kind == ActionKind.CREATE_C_CONTAINER]
        check('second reconcile pass creates NO new containers (idempotent)',
              len(creates2) == 0, f'{len(creates2)} create action(s)')
        check('second pass issues no docker run', len(docker2.runs()) == 0,
              f'{len(docker2.runs())} run call(s)')
        check('second pass clones no AVDs', bridge2.cloned == [],
              repr(bridge2.cloned))

        # ---- GROUP A3: opt-out removes both --------------------------------
        print('--- GROUP A3: two-user opt-out ---')
        docker3 = FakeDocker()
        bridge3 = FakeWindowsBridge()
        runtime3 = fresh_runtime(docker3, bridge3)
        actions3 = apply_category_c_actions([], state, runtime3)
        removes = [a for a in actions3
                   if a.kind == ActionKind.REMOVE_C_CONTAINER]
        check('opt-out removes exactly 2 Marionette containers',
              len(removes) == 2, f'{len(removes)} remove action(s)')
        check('both remove actions succeeded',
              all(a.success for a in removes),
              '; '.join(f'{a.user_safe_id}:{a.error}' for a in removes
                        if not a.success) or 'all ok')
        check('opt-out deleted both per-user AVDs via the windows-bridge',
              sorted(bridge3.deleted) == sorted([sj, st]),
              repr(bridge3.deleted))
        check('reconciler state is empty after opt-out',
              len(state.existing_containers) == 0,
              f'{len(state.existing_containers)} container(s) left')

        # ---- GROUP A4: adversarial user_safe_id refused --------------------
        print('--- GROUP A4: path-traversal hardening ---')
        adversarial = ['.', '..', 'a/b', 'a\\b', '/abs', '-leading',
                       '', 'x' * 33]
        docker4 = FakeDocker()
        bridge4 = FakeWindowsBridge()
        runtime4 = fresh_runtime(docker4, bridge4)
        state4 = CategoryCExistingState()
        bad_actions = apply_category_c_actions(
            [PerUserContainerEntry('marionette', bad, 'emulator_avd')
             for bad in adversarial],
            state4, runtime4,
        )
        skipped = [a for a in bad_actions
                   if a.kind == ActionKind.SKIP_INVALID_USER_SAFE_ID]
        check('every adversarial user_safe_id is refused',
              len(skipped) == len(adversarial),
              f'{len(skipped)}/{len(adversarial)} refused')
        check('no docker container is run for any adversarial id',
              len(docker4.runs()) == 0, f'{len(docker4.runs())} run call(s)')
        check('no AVD is cloned for any adversarial id',
              bridge4.cloned == [], repr(bridge4.cloned))

    return _finish()


def _finish() -> int:
    passed = sum(1 for _, ok, _ in _RESULTS if ok)
    total = len(_RESULTS)
    print(f'\n=== T-AP2-TEST3 Part A: {passed}/{total} assertions passed ===')
    if passed == total and total > 0:
        print('T-AP2-TEST3-PARTA GREEN')
        return 0
    print('T-AP2-TEST3-PARTA RED')
    for name, ok, detail in _RESULTS:
        if not ok:
            print(f'  FAILED: {name} -- {detail}')
    return 1


if __name__ == '__main__':
    sys.exit(main())
