# Wildcard TLS via Cloudflare DNS-01 — setup state + the exact Caddy block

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

## ⏳ TODO — operator/human steps (could not be automated)

### Step 1 — Set DNS records to "DNS only" (grey cloud), NOT proxied
The auto-import defaulted the A/CNAME records to **Proxied (orange)**. For our
setup they MUST be **DNS only (grey)** so the WSL box serves traffic + its own
TLS directly (Caddy does ACME DNS-01 and terminates TLS; Cloudflare must NOT
proxy/intercept). In the Cloudflare DNS tab, click each orange cloud → grey for:
`*`, apex (`@`), `www`, `autodiscover`. (MX/TXT have no proxy toggle.)
*(Agent could not reliably flip these toggles over CDP — they're React switches.
Easiest fix: do it in the DNS UI, or via the API once the token exists, see below.)*

### Step 2 — Finish the API token (for Caddy DNS-01)
The agent reached the token form (template **"Edit zone DNS"** = Zone·DNS·Edit)
but the zone-scope dropdown ("All zones from an account" vs "Specific zone")
would not switch reliably over CDP, and "Specific zone → jeltechsolutions.com"
isn't selectable until the zone is **active** (post-nameserver-cutover).
**Recommended order:** do Step 3 (nameserver cutover) FIRST; once the zone goes
**Active**, create the token scoped to **Specific zone → jeltechsolutions.com**:
- Cloudflare dash → My Profile → API Tokens → Create Token → "Edit zone DNS" →
  Use template → Zone Resources: Include · Specific zone · `jeltechsolutions.com`
  → Continue to summary → Create Token → **copy the token** (shown once).
- Store it on the WSL/Windows box as env `CF_API_TOKEN` (never commit it).

### Step 3 — Switch nameservers at Namecheap (the actual cutover)
STAKK's Chrome is NOT logged into the Namecheap account that owns the domain, so
the agent could not do this. In Namecheap → Domain List → `jeltechsolutions.com`
→ Manage → Nameservers → **Custom DNS** → set:
```
alaric.ns.cloudflare.com
carlane.ns.cloudflare.com
```
Save. Propagation is typically 30 min–24 h. **Existing sites keep working** the
whole time because the records were already imported (Step 0 above). Verify with:
```
dig NS jeltechsolutions.com +short          # → *.ns.cloudflare.com
dig oh.jeltechsolutions.com +short          # → 159.196.60.200 (still up)
dig randomtest.jeltechsolutions.com +short  # → 159.196.60.200 (wildcard intact)
```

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
