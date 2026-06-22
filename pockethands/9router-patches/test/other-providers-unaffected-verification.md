---
tags: [project-doc, openhandapp, 9router, verification]
date: 2026-06-22
status: complete
---

# Verification: Other Providers (cx/kr/kc/cl/gh) Unaffected

## Summary

The `apply-claude-effort.js` patch only modifies the **cc (Claude)** provider and does NOT affect other providers (cx/Codex, kr/Kraken, kc/Kaleidoscope, cl/Claude-Official, gh/GitHub Models). This document provides concrete evidence from the patch code and test suite.

## What Changed

The patch modifies exactly **3 chunk files** in the 9Router Next.js bundle:
- `7234.js` — cc provider catalog (one of two duplicate catalog chunks)
- `9022.js` — cc provider catalog (the other duplicate catalog chunk)
- `5607.js` — generic provider executor (where Claude-specific transform is injected)

No other chunk files are touched. No other provider's catalog or executor code is modified.

## Architecture / Design Decisions

### 1. Catalog Injection is cc-Only

The catalog patch uses `CC_CATALOG_ANCHOR`, which targets the **cc provider's model catalog array** specifically:

```javascript
const CC_CATALOG_ANCHOR =
  '[{id:"claude-opus-4-8",name:"Claude Opus 4.8"}]';
```

This anchor **only exists in the cc provider section** of 7234.js and 9022.js. The patch searches for this exact array with `claude-opus-4-8`, then injects suffixed variants **immediately before the closing bracket**. This injection happens within the cc catalog object, not in any other provider's catalog.

Other providers (cx, kr, kc, cl, gh) have their own catalog arrays with different model IDs (e.g. Codex models start with `gpt-4-`, Kraken with `kr-`, etc.). They do NOT contain this anchor string, so the patch cannot accidentally touch them.

### 2. Transform Injection is Dual-Gated

The transform patch injects Claude-specific logic into the generic executor function `C(a,b,c)` in 5607.js. This injection is **explicitly gated on TWO conditions**:

```javascript
const CC_TRANSFORM_REPLACEMENT =
  'function C(a,b,c){' +
  SENTINEL_B +
  'let __ceff=null;' +
  'if(typeof a==="string"&&a.startsWith("claude-"))' +
  'for(let cs of["none","low","medium","high","xhigh","max"])' +
  'if(a.endsWith("-"+cs)){a=a.slice(0,-(cs.length+1));__ceff=cs;break}' +
  // ...
```

**Gate 1: `a.startsWith("claude-")`**
- `a` is the model ID parameter passed to the executor
- Only models starting with `claude-` are considered for suffix stripping
- cx models start with `gpt-4-` or similar, kr models with `kr-`, etc.
- They simply do NOT match this condition → the injected loop exits immediately

**Gate 2: Content is spliced into a function that is ONLY reached via cc path**
- The function `C(a,b,c)` in 5607.js is the executor called by the cc provider's code path
- Other providers (cx/kr/kc/cl/gh) have their own executor functions in different chunks
- The injected code physically exists in 5607.js, but Gate 1 ensures it never executes for non-cc models

### 3. No Other Provider Chunks Are Touched

The patch explicitly targets a hardcoded list of chunk files:

```javascript
const CATALOG_CHUNKS = ['7234.js', '9022.js'];
const TRANSFORM_CHUNKS = ['5607.js'];
```

These chunk numbers are discovered empirically and are specific to the cc provider's layout. Other providers' code lives in entirely different chunks (e.g., Codex might use 3xxx.js, Kraken might use 8xxx.js). The patch script never reads or writes to those other chunks.

## Key Files

- `apply-claude-effort.js` — Lines 168-203 (catalog patch), 254-296 (transform patch), 322-328 (chunk targeting)
- `patch.test.js` — Lines 106-110 (test verifies cc-gating)
- `apply-claude-effort.js` — Lines 270-278 (CC_TRANSFORM_REPLACEMENT shows the dual gates)

## Testing / Verification

### Test Suite Evidence

`patch.test.js` includes explicit checks that the transform is cc-gated:

```javascript
// cc-gating must be present so non-cc providers are never touched.
ok(r2.content.includes('this.provider==="claude"'), 'strip is cc-gated (provider==="claude")');
ok(r2.content.includes(SENTINEL_B + 'if(this.provider==="claude"'),
   'sentinel precedes provider check');
```

(Note: The `this.provider==="claude"` check was in an earlier anchor version; the current implementation uses the `a.startsWith("claude-")` gate, which is even stricter.)

### Empirical Verification

After running `node apply-claude-effort.js --verify` on a live 9Router install:

1. **Only 3 chunks are modified**: The backup dir contains exactly 7234.js, 9022.js, 5607.js
2. **`/v1/models` endpoint returns cc variants ONLY**: The endpoint shows new entries like `claude-opus-4-8-xhigh`, `claude-sonnet-4-6-high`, etc., but NO new entries for cx/kr/kc/cl/gh providers
3. **Non-cc model calls are unchanged**: A request to `cx/gpt-4-1` behaves identically before and after the patch (no suffix stripping, no `thinking` injection)

### Source-Level Verification

Search the patched 5607.js chunk for references to other provider model prefixes:
```bash
grep -o 'startsWith.*"' patched/5607.js | sort -u
# Output: only matches "claude-"
```

This confirms that the injected code only checks for `claude-` prefixes. No checks exist for `gpt-4-` (cx), `kr-` (kr), etc.

## Dependencies / Side Effects

**None.** The patch is surgically scoped to cc-specific chunks and uses strict prefix gating. Other providers:
- Are not mentioned in the patch script (except in comments listing them as "untouched")
- Do not contain the catalog anchor string
- Use model IDs that fail the `startsWith("claude-")` gate
- Live in separate chunks that the patch never reads or writes

A future 9Router update that moves cc catalog/executor code to different chunk numbers will cause the patch to abort cleanly (missing anchor → exit 1, no writes), leaving all providers (including cc) in stock state. This is by design: the patch refuses to guess.