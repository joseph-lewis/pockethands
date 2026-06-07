"""Unit tests for the pure web detection flow (`web_detect_flow.py`, T-W1).

These exercise the §3.1 web install gate — the cheap language gate, the recursive
multi-module file probe (static / vite / cra / next / generic node / blazor-wasm /
dotnet-server / monorepo), the negative cases (non-web repo), and the slug
suggester + reserved-slug denylist — WITHOUT any real network: the provider tree
/ languages / file APIs are all fakes.
"""
from __future__ import annotations

from openhands.server.routes import web_detect_flow as detect


# --------------------------------------------------------------------------
# Fake provider client
# --------------------------------------------------------------------------


def _client(paths, *, langs=None, files=None) -> detect.ProviderClient:
    files = files or {}

    def _list_tree(repo, provider, ref):
        return list(paths)

    def _get_languages(repo, provider):
        return dict(langs or {})

    def _get_file(repo, provider, ref, path):
        return files.get(path)

    return detect.ProviderClient(
        list_tree=_list_tree, get_languages=_get_languages, get_file=_get_file
    )


def _run(client, repo='Owner/my-site', provider='github', ref='main'):
    return detect.detect_web_installable(repo, provider, ref, client)


# --------------------------------------------------------------------------
# language cheap gate
# --------------------------------------------------------------------------


def test_language_gate_skips_obvious_non_web():
    assert detect.language_gate_skips_probe({'Go': 100.0, 'Makefile': 5.0}) is True


def test_language_gate_does_not_skip_when_web_lang_present():
    assert detect.language_gate_skips_probe({'TypeScript': 1, 'CSS': 2}) is False
    assert detect.language_gate_skips_probe({'HTML': 9999}) is False
    assert detect.language_gate_skips_probe({'C#': 100}) is False


def test_language_gate_never_skips_on_empty_map():
    assert detect.language_gate_skips_probe({}) is False


def test_detect_skips_probe_for_non_web_language():
    called = {'tree': 0}

    def _boom(repo, provider, ref):
        called['tree'] += 1
        return []

    client = detect.ProviderClient(
        list_tree=_boom, get_languages=lambda r, p: {'Go': 100.0}
    )
    out = _run(client)
    assert out['installable'] is False
    assert out['languageGateApplied'] is True
    assert out['probed'] is False
    assert called['tree'] == 0  # deep probe was skipped
    assert 'web-buildable' in out['reason']


# --------------------------------------------------------------------------
# positive detection — one fixture per kind
# --------------------------------------------------------------------------


def test_detect_static_html_at_root():
    client = _client(['index.html', 'styles.css', 'app.js'], langs={'HTML': 9999})
    out = _run(client)
    assert out['installable'] is True
    assert out['kind'] == 'static'
    assert out['hostMode'] == 'static'
    assert out['buildCmd'] is None
    assert out['outputDir'] == '.'
    assert out['moduleDir'] == ''


def test_detect_static_html_in_public():
    client = _client(['public/index.html', 'public/main.css'], langs={'HTML': 10})
    out = _run(client)
    assert out['installable'] is True
    assert out['kind'] == 'static'
    assert out['outputDir'] == 'public'
    assert out['moduleDir'] == ''


def test_detect_vite():
    client = _client(
        ['package.json', 'vite.config.ts', 'src/main.tsx', 'index.html'],
        langs={'TypeScript': 9999},
        files={
            'package.json': '{"name":"my-vite","scripts":{"build":"vite build"},'
            '"devDependencies":{"vite":"^5"}}'
        },
    )
    out = _run(client)
    assert out['installable'] is True
    assert out['kind'] == 'vite'
    assert out['hostMode'] == 'static'
    assert out['outputDir'] == 'dist'
    assert out['packageManager'] == 'npm'
    # The repo-root index.html must NOT also surface as a separate static cand.
    kinds = {c['kind'] for c in out['candidates']}
    assert kinds == {'vite'}


def test_detect_cra():
    client = _client(
        ['package.json', 'public/index.html', 'src/App.js'],
        langs={'JavaScript': 9999},
        files={
            'package.json': '{"name":"cra","dependencies":{"react-scripts":"5.0.1"}}'
        },
    )
    out = _run(client)
    assert out['installable'] is True
    assert out['kind'] == 'cra'
    assert out['outputDir'] == 'build'
    assert out['hostMode'] == 'static'


def test_detect_next_ssr_is_container():
    client = _client(
        ['package.json', 'next.config.js', 'pages/index.tsx'],
        langs={'TypeScript': 9999},
        files={
            'package.json': '{"name":"nx","scripts":{"build":"next build"},'
            '"dependencies":{"next":"14"}}'
        },
    )
    out = _run(client)
    assert out['installable'] is True
    assert out['kind'] == 'next'
    assert out['hostMode'] == 'container'
    assert out['outputDir'] == '.next'


def test_detect_next_static_export():
    client = _client(
        ['package.json', 'next.config.js'],
        langs={'TypeScript': 9999},
        files={
            'package.json': '{"name":"nx","scripts":'
            '{"build":"next build && next export"},"dependencies":{"next":"13"}}'
        },
    )
    out = _run(client)
    assert out['kind'] == 'next'
    assert out['hostMode'] == 'static'
    assert out['outputDir'] == 'out'


def test_detect_generic_node_is_container():
    client = _client(
        ['package.json', 'server.js'],
        langs={'JavaScript': 9999},
        files={
            'package.json': '{"name":"srv","scripts":'
            '{"build":"tsc","start":"node dist/server.js"}}'
        },
    )
    out = _run(client)
    assert out['installable'] is True
    assert out['kind'] == 'node'
    assert out['hostMode'] == 'container'
    assert out['outputDir'] is None


def test_detect_blazor_wasm_is_static():
    client = _client(
        ['Client.csproj', 'wwwroot/index.html', 'Program.cs'],
        langs={'C#': 9999},
        files={
            'Client.csproj': '<Project Sdk="Microsoft.NET.Sdk.BlazorWebAssembly">'
            '</Project>'
        },
    )
    out = _run(client)
    assert out['installable'] is True
    assert out['kind'] == 'blazor_wasm'
    assert out['hostMode'] == 'static'
    assert out['outputDir'] == 'bin/Release/**/wwwroot'


def test_detect_dotnet_server_is_container():
    client = _client(
        ['Web.csproj', 'Program.cs', 'Pages/Index.cshtml'],
        langs={'C#': 9999},
        files={'Web.csproj': '<Project Sdk="Microsoft.NET.Sdk.Web"></Project>'},
    )
    out = _run(client)
    assert out['installable'] is True
    assert out['kind'] == 'dotnet'
    assert out['hostMode'] == 'container'
    assert out['outputDir'] is None


# --------------------------------------------------------------------------
# monorepo — multiple candidates, ranked
# --------------------------------------------------------------------------


def test_detect_monorepo_offers_multiple_candidates():
    client = _client(
        [
            'apps/web/package.json',
            'apps/web/vite.config.ts',
            'apps/marketing/package.json',
            'apps/marketing/public/index.html',
        ],
        langs={'TypeScript': 9999},
        files={
            'apps/web/package.json': '{"name":"web",'
            '"devDependencies":{"vite":"^5"}}',
            'apps/marketing/package.json': '{"name":"marketing",'
            '"dependencies":{"react-scripts":"5"}}',
        },
    )
    out = _run(client)
    assert out['installable'] is True
    mods = {(c['kind'], c['moduleDir']) for c in out['candidates']}
    assert ('vite', 'apps/web') in mods
    assert ('cra', 'apps/marketing') in mods
    # vite (95) outranks cra (90) → it is the best candidate.
    assert out['kind'] == 'vite'
    assert out['moduleDir'] == 'apps/web'


# --------------------------------------------------------------------------
# negative — non-web repo
# --------------------------------------------------------------------------


def test_detect_non_web_repo_not_installable():
    client = _client(
        ['main.py', 'requirements.txt', 'README.md'],
        langs={'Python': 9999},
    )
    out = _run(client)
    assert out['installable'] is False
    assert out['kind'] is None
    assert out['candidates'] == []
    assert out['reason']


def test_detect_package_json_without_web_build_not_installable():
    # A library package.json (no build/start, no framework) is not a web app.
    client = _client(
        ['package.json', 'lib/index.js'],
        langs={'JavaScript': 9999},
        files={'package.json': '{"name":"lib","main":"lib/index.js"}'},
    )
    out = _run(client)
    assert out['installable'] is False
    assert 'package.json' in out['reason']


# --------------------------------------------------------------------------
# slug suggester + reserved denylist (§2.3)
# --------------------------------------------------------------------------


def test_slugify_basic():
    assert detect.slugify('MVR Assist!!') == 'mvr-assist'
    assert detect.slugify('My__Cool  App') == 'my-cool-app'
    assert detect.slugify('---weird---') == 'weird'


def test_slugify_trims_to_max_len():
    long = 'a' * 50
    assert len(detect.slugify(long)) == detect.SLUG_MAX_LEN


def test_suggest_slug_from_repo_name():
    assert detect.suggest_slug('mvr-assist/mvrassist-flutter') == 'mvrassist-flutter'
    assert detect.suggest_slug('Owner/My-Cool-Site') == 'my-cool-site'


def test_suggest_slug_avoids_reserved():
    # A repo literally named one of the reserved slugs gets an -app suffix.
    assert detect.suggest_slug('owner/api') == 'api-app'
    assert detect.suggest_slug('owner/admin') == 'admin-app'
    for reserved in detect.RESERVED_SLUGS:
        assert detect.suggest_slug(f'owner/{reserved}') not in detect.RESERVED_SLUGS


def test_suggest_slug_uses_module_dir_for_monorepo():
    assert detect.suggest_slug('owner/mono', 'apps/storefront') == 'storefront'


def test_detect_includes_slug_suggestion():
    client = _client(['index.html'], langs={'HTML': 1})
    out = _run(client, repo='Owner/my-site')
    assert out['slugSuggestion'] == 'my-site'


# --------------------------------------------------------------------------
# cache key + tree-list infra failure
# --------------------------------------------------------------------------


def test_cache_key_is_stable_and_provider_normalised():
    a = detect.web_detect_cache_key('Owner/Repo', 'GitHub', 'main')
    b = detect.web_detect_cache_key('Owner/Repo', 'github', 'main')
    assert a == b


def test_tree_list_failure_raises_build_error():
    def _boom(repo, provider, ref):
        raise RuntimeError('tree API 500')

    client = detect.ProviderClient(
        list_tree=_boom, get_languages=lambda r, p: {'HTML': 1}
    )
    try:
        _run(client)
    except detect.BuildError as exc:
        assert exc.reason == 'probe_failed'
        assert exc.status == 502
        assert exc.classified is None
    else:  # pragma: no cover
        raise AssertionError('expected BuildError')
