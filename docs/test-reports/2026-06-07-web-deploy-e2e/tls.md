# T-W6 — Wildcard TLS (DNS-01 PRIMARY) + on-demand fallback gate

> Task: T-W6 of the GoCode Web-Deploy PRD (§3.4). Two deliverables: (1) the
> operator runbook for the DNS-01 wildcard cert (drafted), and (2) Ralph's actual
> build job — the PUBLIC `GET /api/v1/web/tls-ask` endpoint that backs Caddy's
> on-demand-TLS `ask` gate and the reaper's "stop serving expired slugs" signal.
> Deployed `e3d9abf-patches-v66`; live-verified against `https://oh.jeltechsolutions.com`.

## What shipped this iter

| Piece | Where | Status |
|---|---|---|
| DNS-01 wildcard runbook (xcaddy + Cloudflare plugin + Caddyfile block) | `CADDY_BLOCK.md` | ✅ drafted earlier (real CF zone `437f6efaf58b9cfb66385dc30d54687b`, NS = alaric/carlane.ns.cloudflare.com) — NOT re-drafted |
| On-demand fallback Caddy block (`on_demand_tls { ask … }`) | `CADDY_BLOCK.md` §Fallback | ✅ present, points at `/api/v1/web/tls-ask` |
| `GET /api/v1/web/tls-ask?domain=` (PUBLIC) | `web_deploy.py` | ✅ implemented + deployed v66 |
| `tls_ask_is_live()` pure decision | `web_host.py` | ✅ + unit-tested |
| `WebRegistry.live_record()` global expiry-aware lookup | `web_registry.py` | ✅ + unit-tested |

The endpoint returns `200 {"authorized":true}` iff `domain` is a provisioned,
non-expired `<slug>.jeltechsolutions.com` host; everything else (apex, reserved
label, multi-level subdomain, foreign host, unknown/expired slug) returns
`404 {"authorized":false}` so Caddy will NOT mint a cert for it. It is the ONLY
unauthenticated route on the web router and leaks nothing beyond "is this slug
live" (already public via DNS).

## Deploy

| Check | Result |
|---|---|
| Docker build v66 (FROM v65) — tls-ask route mounted | ✅ in-image smoke: `web v66 tls-ask smoke OK: ['/api/v1/web/tls-ask']` |
| `systemctl --user restart openhands-app` boot health | ✅ `active`, running image `pockethands-openhands:e3d9abf-patches-v66`, `oh` root serves normal app |
| Env bump | `POCKETHANDS_IMAGE` → `…-v66` (backup `openhands-app.env.bak-pre-v66-tlsask`) |

## LIVE results (against `https://oh.jeltechsolutions.com`, NO Authorization header — proving PUBLIC)

The live registry holds the operator's real T-W3/T-W4 static deploys (`spoon-knife`,
`tw4-second`, owner `github:42229769`, non-expired 90-day records on the host-mounted
state dir), so `spoon-knife` is a genuine live slug for the 200 case.

```
GET /api/v1/web/tls-ask?domain=spoon-knife.jeltechsolutions.com       -> 200 {"authorized":true}   # live slug
GET /api/v1/web/tls-ask?domain=nosuchslug123.jeltechsolutions.com     -> 404 {"authorized":false}  # unknown slug
GET /api/v1/web/tls-ask?domain=oh.jeltechsolutions.com                -> 404 {"authorized":false}  # reserved label
GET /api/v1/web/tls-ask?domain=jeltechsolutions.com                   -> 404 {"authorized":false}  # apex
GET /api/v1/web/tls-ask?domain=foo.spoon-knife.jeltechsolutions.com   -> 404 {"authorized":false}  # multi-level
GET /api/v1/web/tls-ask?domain=spoon-knife.evil.com                   -> 404 {"authorized":false}  # foreign host
GET /api/v1/web/tls-ask            (no domain param)                  -> 422                        # required-param validation
GET /api/v1/web/sites              (no JWT)                           -> 401                        # sibling routes STILL JWT-guarded (no regression)
GET /                              (Host: oh.jeltechsolutions.com)    -> 200 <title>OpenHands</title>  # normal app intact
```

## Unit tests (headless on the Mac dev box)

`tests/web_deploy/` total **145 passed** (124 prior + 21 new):

- `test_web_registry.py::test_live_record_*` (7) — returns a non-expired record;
  resolves globally with NO caller identity (Caddy/the reaper have no JWT);
  expired → `None`; unknown → `None`; reserved label → `None`; blank/invalid slug
  → `None`; `expires_at=None` (no TTL) → live.
- `test_web_host.py::test_tls_ask_*` (14) — live slug authorized; strips port/case;
  unknown/expired denied; each reserved label (`oh`/`www`/`api`/`admin`/`app`)
  denied; apex denied; multi-level subdomain denied; foreign host denied;
  blank/`None` denied; the gate is global (another user's live slug IS authorized,
  an unrelated name is not).

## Wildcard DNS-01 leg — BLOCKED-ON-OPERATOR (not faked)

The PRIMARY production path (one auto-renewed `*.jeltechsolutions.com` cert via
ACME DNS-01) requires three operator-only legs Ralph cannot perform (no browser,
no STAKK/Namecheap creds, no Windows-host access):

1. Cloudflare nameserver cutover at Namecheap (`alaric`/`carlane.ns.cloudflare.com`).
2. Create the `CF_API_TOKEN` (scoped to the zone once it goes Active).
3. `xcaddy build --with github.com/caddy-dns/cloudflare`, swap `C:\Caddy\caddy.exe`,
   add the `*.jeltechsolutions.com { tls { dns cloudflare {env.CF_API_TOKEN} } … }`
   block, `caddy validate` + reload.

Full verbatim runbook: `CADDY_BLOCK.md`. **Acceptance check to run once applied**
(do NOT tick this until proven):

```bash
echo | openssl s_client -connect anyslug.jeltechsolutions.com:443 \
  -servername anyslug.jeltechsolutions.com 2>/dev/null \
  | openssl x509 -noout -subject -issuer -dates
# expect subject = CN=*.jeltechsolutions.com (issuer = Let's Encrypt), a brand-new
# slug serving instantly with ZERO new per-site issuance.
```

Until the operator applies it, the on-demand fallback (proven live above) issues a
per-subdomain free LE cert on first hit, gated by this `tls-ask` endpoint
(~50 new/week LE cap). The endpoint is required for BOTH paths (the reaper uses it
to stop serving expired slugs regardless of which TLS mechanism is live).

## Rollback

`/home/claude/openhands-app.env.bak-pre-v66-tlsask` preserves the v65 image tag;
v60–v65 images retained. Re-point `POCKETHANDS_IMAGE` + `systemctl --user restart`.
