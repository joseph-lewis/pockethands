# Web hosting TLS — setup state + the exact Caddy block

## 🟢 LIVE AND WORKING (2026-06-07 ~14:35) — on-demand TLS path complete

**Publishing a site → public HTTPS now works end-to-end with zero manual steps.**
Verified live:
- `https://spoon-knife.jeltechsolutions.com/` → **HTTP 200** over an auto-issued
  Let's Encrypt cert (`CN=spoon-knife.jeltechsolutions.com`).
- `https://tw4-second.jeltechsolutions.com/` → **HTTP 200**.
- Unknown slug `random-not-a-site-xyz` → **refused, no cert** (the `tls-ask` gate
  blocks cert issuance for non-sites — security working).
- Existing sites unaffected: `oh`→200, `ai2`→404(normal root), `iworkrapp.com`→307(normal redirect).

**What's live:** stock Caddy v2.7.6 on the Windows host now has (a) `on_demand_tls`
in the global block pointing at `http://localhost:3000/api/v1/web/tls-ask`, and
(b) a `*.jeltechsolutions.com { tls { on_demand } reverse_proxy localhost:3000 }`
catch-all. Backup of the pre-change Caddyfile: `C:\Caddy\Caddyfile.bak.20260607-1430`.
DNS is fully delegated to Cloudflare (NS = alaric/carlane.ns.cloudflare.com, zone
Active). The `CF_API_TOKEN` for the (optional) wildcard upgrade is created + verified
and stored at `~/.config/openhandapp/cloudflare_dns_token` (chmod 600, Mac-side).

**Remaining (OPTIONAL, not blocking):** the DNS-01 *wildcard* upgrade below
(unlimited certs, no 50/week cap) needs an xcaddy binary swap — defer until volume
warrants it. On-demand covers launch volume fine for now.

---

# (Original) Wildcard TLS via Cloudflare DNS-01 — setup state + the exact Caddy block

> Status as of 2026-06-07 (set up via agent-browser on the STAKK Chrome profile,
> Cloudflare account **Admin@stakksoftware.com**, account id
> `437f6efaf58b9cfb66385dc30d54687b`). This file is the operator runbook for the
> one-time host change referenced by PRD §3.4/§3.7/§7 and task T-W6.

## ✅ DONE automatically (verified live)

1. **Cloudflare zone added:** `jeltechsolutions.com` is added to the
   stakksoftware.com Cloudflare account (status: **pending nameserver change**).
2. **Auto-scan captured ALL existing records** (verified on the review screen —
   nothing will break when DNS cuts over, INCLUDING live Microsoft-365 email):

   | Type | Name | Content | Proxy (must be) |
   |---|---|---|---|
   | A | `*` | 159.196.60.200 | **DNS only (grey)** |
   | A | `@` (apex) | 192.64.119.140 | **DNS only (grey)** |
   | A | `www` | 192.64.119.140 | **DNS only (grey)** |
   | CNAME | `autodiscover` | autodiscover.outlook.com | DNS only |
   | MX | `@` | jeltechsolutions-com.mail.protection.outlook.com (pri 0) | n/a |
   | TXT | `@` | `v=spf1 include:spf.protection.outlook.com -all` | n/a |
   | TXT | `@` | `MS=ms11321328` | n/a |

3. **Assigned Cloudflare nameservers (set these at Namecheap):**
   - `alaric.ns.cloudflare.com`
   - `carlane.ns.cloudflare.com`

## ✅ ALSO DONE automatically (2026-06-07, via agent-browser)

### ✅ Step A — Nameservers switched at Namecheap (DONE)
In Namecheap (account **jiewl142**) → Domain List → `jeltechsolutions.com` →
Nameservers set to **Custom DNS**:
```
alaric.ns.cloudflare.com
carlane.ns.cloudflare.com
```
Saved + verified (page reload shows Custom DNS persisted; the Redirect sections
now say "must first change nameservers to Namecheap default" = confirms custom NS
is active). Domain registration is ACTIVE until **Sep 4 2026** (Namecheap remains
the registrar). **Propagation to public DNS is in progress** (30 min–few hours);
existing sites keep working throughout because all records were pre-imported.
Verify propagation with:
```
dig NS jeltechsolutions.com +short          # → alaric/carlane.ns.cloudflare.com (once propagated)
dig oh.jeltechsolutions.com +short          # → 159.196.60.200 (still up)
dig randomtest.jeltechsolutions.com +short  # → 159.196.60.200 (wildcard intact)
```

### ✅ Step B — All A/CNAME records set to "DNS only" (grey cloud) (DONE)
In Cloudflare DNS, the 4 proxiable records were flipped from Proxied → **DNS only**
(verified, "DNS record updated successfully" toasts): `*`, apex (`@`), `www`,
`autodiscover`. (MX + 2×TXT are inherently DNS-only.) So once the zone activates,
traffic + TLS go straight to the WSL box; Cloudflare does NOT proxy/intercept.

## ⏳ TODO — the ONE remaining step (waits on DNS propagation)

### Step C — Create the Caddy API token (do AFTER the zone goes Active)
The token must scope to the zone, and "Specific zone → jeltechsolutions.com"
only becomes selectable once Cloudflare marks the zone **Active** (after the NS
change propagates). The agent reached the "Edit zone DNS" token form but the
zone-scope React-Select wouldn't switch over CDP AND the zone wasn't Active yet.
**When the zone shows Active** (Cloudflare dash → jeltechsolutions.com → "Active"),
create the token:
- Cloudflare dash → My Profile → API Tokens → Create Token → **"Edit zone DNS"**
  → Use template → Zone Resources: Include · **Specific zone** · `jeltechsolutions.com`
  → Continue to summary → Create Token → **copy the token** (shown once).
- (Or just leave scope at "All zones from an account" — also valid; this CF
  account only hosts this one domain's DNS.)
- Store it on the Windows box as machine env `CF_API_TOKEN` (never commit it):
  `setx CF_API_TOKEN "<token>" /M`

## The Caddy change on the Windows box (after Steps 1–3)

Caddy needs the Cloudflare DNS plugin compiled in (stock `caddy.exe` v2.7.6 lacks
DNS plugins). Build a custom binary with xcaddy, back up + swap, then add the
wildcard block.

```powershell
# 1) Build custom Caddy with the Cloudflare DNS module (on any machine w/ Go, or use
#    a prebuilt from caddyserver.com/download?package=github.com%2Fcaddy-dns%2Fcloudflare)
xcaddy build --with github.com/caddy-dns/cloudflare

# 2) On the Windows box: back up + swap the binary
Copy-Item C:\Caddy\caddy.exe C:\Caddy\caddy.exe.bak.20260607
Copy-Item .\caddy.exe C:\Caddy\caddy.exe -Force
C:\Caddy\caddy.exe list-modules | findstr dns.providers.cloudflare   # must print the module

# 3) Set the token as a machine env var so Caddy can read {env.CF_API_TOKEN}
setx CF_API_TOKEN "<paste-token>" /M
```

Append this block to `C:\Caddy\Caddyfile` (the existing `oh.`/`ai2.` explicit
blocks still match first — most-specific host wins — so nothing existing breaks):

```caddyfile
# Wildcard TLS for GoCode web-app hosting (DNS-01, auto-renewed, covers ALL
# *.jeltechsolutions.com subdomains under ONE cert — the Vercel model).
*.jeltechsolutions.com {
    tls {
        dns cloudflare {env.CF_API_TOKEN}
    }
    reverse_proxy localhost:3000 {
        header_up Host {host}
        header_up X-Forwarded-Proto {scheme}
        header_up X-Forwarded-For {remote}
        transport http {
            dial_timeout 10s
            response_header_timeout 600s
            read_timeout 600s
            write_timeout 600s
        }
    }
    request_body { max_size 50MB }
    encode zstd gzip
}
```

Then validate + reload:
```powershell
C:\Caddy\caddy.exe validate --config C:\Caddy\Caddyfile
C:\Caddy\caddy.exe reload --config C:\Caddy\Caddyfile
```

## Verify the wildcard works (the T-W6 acceptance check)
```bash
# Any brand-new slug must serve over a *.jeltechsolutions.com cert with NO new issuance:
echo | openssl s_client -connect anyslug.jeltechsolutions.com:443 \
  -servername anyslug.jeltechsolutions.com 2>/dev/null \
  | openssl x509 -noout -subject -issuer -dates
# subject should be  CN=*.jeltechsolutions.com  (issuer = Let's Encrypt)
```

## Fallback (if the operator declines the DNS-01 token / xcaddy build)
Use Caddy on-demand TLS instead (per-subdomain free LE cert, ~50 new/week cap):
```caddyfile
{
    on_demand_tls { ask http://localhost:3000/api/v1/web/tls-ask }
}
https:// {
    tls { on_demand }
    reverse_proxy localhost:3000 { header_up Host {host} }
}
```
This needs the server's `GET /api/v1/web/tls-ask` endpoint (built in T-W6 anyway).
