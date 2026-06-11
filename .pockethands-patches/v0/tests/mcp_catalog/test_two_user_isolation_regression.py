"""Two-user isolation regression test (T22, PRD §8).

PRD §8 commissions this as the keystone isolation check for the whole MCP-redesign
PRD, mirroring the structure of `test_background_reconciler_two_users.py`:

    Two users (`alice`, `bob`) EACH, against their OWN per-user namespace:
      1. opt into all SIX catalog MCPs (the five default-ON via the real
         `seed_default_opt_ins` seeding path, T16, plus `dbmcp` via `_do_opt_in`,
         T-AP2-API1) — which also attaches each MCP's bundled usage rule into the
         user's microagents dir (T17, PRD §5.3.1);
      2. add a self-hosted *remote* MCP through the §4.4 validated-add path
         (classified portable by the shared `classify`, then written into
         `mcp_config.servers` as a `{url, headers}` entry, PRD §4.3);
      3. import their own global rules into their microagents namespace through the
         shared importer core `import_into_user_namespace` (T20, PRD §7.5); and
      4. submit `mcp_requests` rows (T11/T10).

Then assert the AGENTS.md rule #3 invariant: **neither user's settings, microagents,
nor mcp_request rows ever contain the other user's data** — no cross-talk in the
per-user settings JSON, the per-user microagents dir, the catalog server entries'
`X-User-Id` headers, the self-hosted remote URLs/secrets, or the request store.

Everything is redirected into `tmp_path` via the env overrides the production code
reads (`OH_USER_SETTINGS_DIR`, `OH_USER_LOCKS_DIR`, `OH_MCP_CATALOG_REPO_PATH`,
`OPENHANDS_STATE_DIR`, `OH_RECONCILER_QUEUE_PATH`, `OH_MCP_REQUESTS_DB_PATH`), so
no test touches `/data/openhands`, `/.openhands`, or a real database. This is the
in-loop, no-docker variant of the §8 isolation review; the real-docker multi-user
variant is Joseph's E2E job (standing E2E policy).

NOTE on the two MCP subsystems (PRD §3.1 — "do not merge them"): catalog opt-ins
write `mcp_config.servers` as a name→entry MAP (`_do_opt_in`), while the repo/paste
importer core (async since patches-v72) writes the SDK-canonical
`mcp_config.mcpServers` map through the pydantic ``Settings`` model. We keep ONE
on-disk settings file per user as the single source of truth, route the
self-hosted remote through the map-shaped validated-add, and drive the importer
for the user's RULES (microagents) only — `entries=[]` keeps the importer off the
settings file entirely, so each subsystem runs on its native shape and no latent
seam is forced. Importer MCP-portability behaviour is covered by T19/T20; this
test's job is cross-user isolation.
"""
from __future__ import annotations

import asyncio
import json
from pathlib import Path
from types import SimpleNamespace

import pytest

from openhands.server.agent_config_import.core import (
    ImportResult,
    classify,
    import_into_user_namespace,
)
from openhands.server.mcp_opt_ins import router as opt_router
from openhands.server.mcp_opt_ins.default_seed import seed_default_opt_ins
from openhands.server.mcp_requests import storage
from openhands.server.mcp_requests.config import DB_PATH_ENV
from openhands.server.mcp_requests.models import STATUS_NEW, TRANSPORT_REMOTE

USER_A = 'alice'
USER_B = 'bob'

# The five default-ON catalog MCPs (PRD §5.1) + dbmcp (opt-in only, PRD §5.1.1)
# = the "all six" the §8 isolation test opts each user into.
DEFAULT_FIVE = ('sentinel', 'obsidian', 'mempalace', 'playwright', 'marionette')
ALL_SIX = (*DEFAULT_FIVE, 'dbmcp')

# Each default MCP carries exactly one bundled rule; dbmcp carries none — so a
# user who opts into all six ends up with five attached `mcp-<name>-<stem>.md`.
EXPECTED_BUNDLED_RULES = {f'mcp-{name}-{name}.md' for name in DEFAULT_FIVE}

# Minimal category-C catalog entries. Each default MCP points `bundled_rules` at a
# `rules/<name>.md` source; dbmcp has none (mirrors the real catalog). Ports just
# need to be ints so `_server_entry` builds `http://oh-mcp-<name>:<port>`.
_PORTS = {
    'sentinel': 7777, 'obsidian': 7778, 'mempalace': 8765,
    'playwright': 6000, 'marionette': 5900, 'dbmcp': 7779,
}


def _catalog_yaml(name: str) -> str:
    lines = [f'name: {name}', 'image: built-locally', f'port: {_PORTS[name]}']
    if name != 'dbmcp':
        lines += ['bundled_rules:', f'  - rules/{name}.md']
    lines += ['isolation:', '  category: C',
              '  per_user_resource:', '    type: container_per_user']
    return '\n'.join(lines) + '\n'


class _FileSettingsStore:
    """Async stand-in mirroring the REAL FileSettingsStore contract the shared
    importer core expects (`await load() -> Settings | None`,
    `await store(settings)`). This test drives the importer with `entries=[]`
    (rules-only — see module docstring), which the v72 core short-circuits
    before ever touching the settings store; these methods fail LOUDLY if
    that invariant is ever broken, because a real load/store here would have
    to round-trip the opt-in engine's raw-JSON file through the pydantic
    ``Settings`` model and could silently reshape it."""

    def __init__(self, path: Path) -> None:
        self._path = path
        self.load_calls = 0
        self.store_calls = 0

    async def load(self):
        self.load_calls += 1
        raise AssertionError(
            'rules-only import (entries=[]) must not load settings'
        )

    async def store(self, settings) -> None:
        self.store_calls += 1
        raise AssertionError(
            'rules-only import (entries=[]) must not store settings'
        )


@pytest.fixture
def env(tmp_path: Path, monkeypatch: pytest.MonkeyPatch) -> SimpleNamespace:
    settings_dir = tmp_path / 'settings'
    catalog_dir = tmp_path / 'catalog'
    state_dir = tmp_path / 'state'
    settings_dir.mkdir()
    catalog_dir.mkdir()
    (catalog_dir / 'rules').mkdir()

    monkeypatch.setenv('OH_USER_SETTINGS_DIR', str(settings_dir))
    monkeypatch.setenv('OH_USER_LOCKS_DIR', str(tmp_path / 'locks'))
    monkeypatch.setenv('OH_MCP_CATALOG_REPO_PATH', str(catalog_dir))
    monkeypatch.setenv('OPENHANDS_STATE_DIR', str(state_dir))
    monkeypatch.setenv('OH_RECONCILER_QUEUE_PATH', str(tmp_path / 'queue.json'))

    db_path = tmp_path / 'mcp_requests' / 'mcp_requests.db'
    monkeypatch.setenv(DB_PATH_ENV, str(db_path))
    storage.reset_engine_cache()

    for name in ALL_SIX:
        (catalog_dir / f'{name}.yml').write_text(_catalog_yaml(name))
    for name in DEFAULT_FIVE:
        # Each rule body names ITS OWN MCP — never another user — so any
        # cross-user leak would have to come from the namespace, not the content.
        (catalog_dir / 'rules' / f'{name}.md').write_text(
            f'# {name}\nHow to use the {name} MCP.\n'
        )

    def settings_path(user: str) -> Path:
        return settings_dir / f'{user}.json'

    def seed_settings_file(user: str) -> Path:
        path = settings_path(user)
        path.write_text(json.dumps({
            'user_id': user,
            'agent_settings': {
                'model': 'claude-opus-4-8',
                'mcp_config': {'servers': {}},
                'mcp_opt_ins': [],
                'mcp_opt_in_history': [],
            },
        }))
        return path

    def microagents_dir(user: str) -> Path:
        return state_dir / 'users' / user / 'microagents'

    yield SimpleNamespace(
        settings_path=settings_path,
        seed_settings_file=seed_settings_file,
        microagents_dir=microagents_dir,
        catalog_dir=catalog_dir,
        db_path=db_path,
    )
    storage.reset_engine_cache()


def _self_hosted_remote_url(user: str) -> str:
    return f'https://mcp.{user}.example.com/shttp'


def _self_hosted_remote_token(user: str) -> str:
    # A per-user "secret" we can grep for to prove it never crosses namespaces.
    return f'tok-{user}-supersecret'


def _validated_add_remote(settings_path: Path, user: str) -> None:
    """Add a self-hosted remote via the §4.4 validated-add path.

    Runs the entry through the shared `classify` gate (server-authoritative,
    "never trust the client") and, only if portable, writes it into the user's
    `mcp_config.servers` map as the §4.3 `{url, headers}` shape. Per §4.3 a
    user's own server gets NO `X-User-Id` injection — but it is stored ONLY in
    this user's settings file, so it can never reach another user.
    """
    url = _self_hosted_remote_url(user)
    entry = {'name': 'my-self-hosted', 'url': url,
             'headers': {'Authorization': f'Bearer {_self_hosted_remote_token(user)}'}}
    classification = classify(entry)
    assert classification['portable'], 'a url-remote must classify portable (§4.2)'

    data = json.loads(settings_path.read_text())
    servers = data['agent_settings']['mcp_config']['servers']
    servers['my-self-hosted'] = {'url': url, 'headers': entry['headers']}
    settings_path.write_text(json.dumps(data, indent=2))


def _provision_user(env: SimpleNamespace, user: str) -> ImportResult:
    """Run the full per-user sequence: seed → opt into all six → add remote →
    import rules → submit two mcp_requests rows."""
    settings_path = env.seed_settings_file(user)

    # (1) opt into the five defaults via the real seeding path (T16) ...
    summary = seed_default_opt_ins(user)
    assert sorted(summary['seeded']) == sorted(DEFAULT_FIVE)
    # ... plus dbmcp via a direct opt-in (T-AP2-API1) → all six.
    dbmcp_entry = opt_router._load_catalog_entry(env.catalog_dir, 'dbmcp')
    opt_router._do_opt_in(user, 'dbmcp', dbmcp_entry)

    # (2) add the user's own self-hosted remote (§4.3 / §4.4).
    _validated_add_remote(settings_path, user)

    # (3) import the user's global rules into THEIR microagents namespace via the
    # shared importer core (T20; async since v72 — driven with asyncio.run).
    # entries=[] keeps the importer off the settings file entirely (see module
    # docstring); we exercise the rules/microagents channel.
    store = _FileSettingsStore(settings_path)
    result = asyncio.run(import_into_user_namespace(
        user_id=user,
        entries=[],
        microagents=[(f'{user}-personal-rule', f'# {user}\n{user} private notes.\n')],
        prompts=[],
        settings_store=store,
        user_microagents_dir=env.microagents_dir(user),
    ))
    assert result.errors == [], result.errors
    assert result.synced_rules == 1
    assert store.load_calls == 0 and store.store_calls == 0

    # (4) submit two mcp_requests rows carrying a per-user secret in raw_entry_json.
    factory = storage.get_session_factory()
    with factory() as s:
        storage.insert_request(
            s, user_safe_id=user, mcp_name=f'{user}-Linear',
            source_info=f'https://linear.app for {user}',
            transport_hint=TRANSPORT_REMOTE,
            raw_entry_json=json.dumps({'token': _self_hosted_remote_token(user)}),
        )
        storage.insert_request(
            s, user_safe_id=user, mcp_name=f'{user}-Figma',
            source_info=f'npm i @figma/mcp ({user})',
        )
    return result


# ─── Headline: two fully-provisioned users, zero cross-talk ───────────────────


def test_two_user_full_provision_has_no_cross_talk(env: SimpleNamespace) -> None:
    _provision_user(env, USER_A)
    _provision_user(env, USER_B)

    a_text = env.settings_path(USER_A).read_text()
    b_text = env.settings_path(USER_B).read_text()

    # Each user's settings file is self-contained: it references its OWN id and
    # NEVER the other user's id or the other user's self-hosted secret/URL.
    assert USER_A in a_text and USER_B not in a_text
    assert USER_B in b_text and USER_A not in b_text
    assert _self_hosted_remote_token(USER_B) not in a_text
    assert _self_hosted_remote_token(USER_A) not in b_text
    assert _self_hosted_remote_url(USER_B) not in a_text
    assert _self_hosted_remote_url(USER_A) not in b_text


def test_each_user_opted_into_all_six_with_own_isolation_headers(
    env: SimpleNamespace,
) -> None:
    _provision_user(env, USER_A)
    _provision_user(env, USER_B)

    for user, other in ((USER_A, USER_B), (USER_B, USER_A)):
        agent = json.loads(env.settings_path(user).read_text())['agent_settings']
        opted = {e['name'] for e in agent['mcp_opt_ins']}
        assert opted == set(ALL_SIX), f'{user} must be opted into all six'

        servers = agent['mcp_config']['servers']
        # Every catalog server entry carries THIS user's X-User-Id, never the
        # other user's — the per-user isolation header (PRD §6.3 / §8).
        for name in ALL_SIX:
            assert name in servers
            headers = servers[name].get('headers', {})
            assert headers.get('X-User-Id') == user
            assert headers.get('X-User-Id') != other
        # The self-hosted remote is the user's own (§4.3 — no X-User-Id), stored
        # only here.
        assert servers['my-self-hosted']['url'] == _self_hosted_remote_url(user)


def test_microagents_namespaces_are_isolated(env: SimpleNamespace) -> None:
    _provision_user(env, USER_A)
    _provision_user(env, USER_B)

    a_dir = env.microagents_dir(USER_A)
    b_dir = env.microagents_dir(USER_B)
    assert a_dir != b_dir and a_dir.is_dir() and b_dir.is_dir()

    for user, mdir in ((USER_A, a_dir), (USER_B, b_dir)):
        names = {p.name for p in mdir.glob('*.md')}
        # Five bundled rules (dbmcp has none) + the user's own imported rule.
        assert EXPECTED_BUNDLED_RULES <= names
        assert f'{user}-personal-rule.md' in names
        # The OTHER user's imported rule never appears in this user's dir.
        other = USER_B if user == USER_A else USER_A
        assert f'{other}-personal-rule.md' not in names
        # No file content references the other user.
        for p in mdir.glob('*.md'):
            assert other not in p.read_text()


def test_mcp_request_rows_are_isolated_per_user(env: SimpleNamespace) -> None:
    _provision_user(env, USER_A)
    _provision_user(env, USER_B)

    factory = storage.get_session_factory()
    with factory() as s:
        a_rows = storage.list_requests(s, user_safe_id=USER_A)
        b_rows = storage.list_requests(s, user_safe_id=USER_B)
        all_rows = storage.list_requests(s)  # admin cross-user view

    assert len(a_rows) == 2 and all(r['user_safe_id'] == USER_A for r in a_rows)
    assert len(b_rows) == 2 and all(r['user_safe_id'] == USER_B for r in b_rows)
    assert all(r['status'] == STATUS_NEW for r in a_rows + b_rows)
    assert len(all_rows) == 4  # admin sees both users' rows

    # A user's own secret (in raw_entry_json) never appears in the other's rows.
    # `default=str` renders the rows' datetime columns (created_at, etc.) so the
    # whole row — every column — is searched for cross-user leakage.
    a_blob = json.dumps(a_rows, default=str)
    b_blob = json.dumps(b_rows, default=str)
    assert _self_hosted_remote_token(USER_B) not in a_blob
    assert _self_hosted_remote_token(USER_A) not in b_blob
    assert USER_B not in a_blob and USER_A not in b_blob


def test_provisioning_order_does_not_leak_across_users(env: SimpleNamespace) -> None:
    """Interleaving the two users' provisioning (B before A) yields the same
    isolation — there is no shared mutable state that a particular order could
    leak through."""
    _provision_user(env, USER_B)
    _provision_user(env, USER_A)

    a_text = env.settings_path(USER_A).read_text()
    b_text = env.settings_path(USER_B).read_text()
    assert USER_B not in a_text and USER_A not in b_text

    factory = storage.get_session_factory()
    with factory() as s:
        assert len(storage.list_requests(s, user_safe_id=USER_A)) == 2
        assert len(storage.list_requests(s, user_safe_id=USER_B)) == 2
