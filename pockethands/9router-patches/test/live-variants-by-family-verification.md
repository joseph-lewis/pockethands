---
tags: [project-doc, openhandapp, 9router, claude, verification, e2e]
date: 2026-06-22
status: complete
---

# Live Verification: Effort Variants Exist for Opus + Sonnet + Haiku Families

## Task
Verify that effort variants exist for opus, sonnet, and haiku families in the live 9Router deployment at `ai.jeltechsolutions.com`.

## Verification Method
```bash
curl -s -H "Authorization: Bearer $HOMER_9ROUTER_API_KEY" \
  https://ai.jeltechsolutions.com/v1/models | \
  python3 -c "import json,sys; cc=[m for m in json.load(sys.stdin)['data'] if m['id'].startswith('cc/')]; ..."
```

## Results

### Summary
- **Total cc models in /v1/models**: 31
- **Base models (no effort suffix)**: 7
- **Variants (with effort suffix)**: 24

### By Family

#### Opus Family
- `cc/claude-opus-4-8` - base + 6 variants (`-none`, `-low`, `-medium`, `-high`, `-xhigh`, `-max`) ✓
- `cc/claude-opus-4-7` - base + 6 variants ✓
- `cc/claude-opus-4-6` - base only (not in `CC_BASE_MODELS` patch source - expected)
- `cc/claude-opus-4-5-20251101` - base only (not in `CC_BASE_MODELS` patch source - expected)

**OPUS VERIFICATION**: ✓ Pass - opus-4-8 and opus-4-7 (the primary opus models) have full variant coverage

#### Sonnet Family
- `cc/claude-sonnet-4-6` - base + 6 variants ✓
- `cc/claude-sonnet-4-5-20250929` - base only (not in `CC_BASE_MODELS` patch source - expected)

**SONNET VERIFICATION**: ✓ Pass - sonnet-4-6 (the primary sonnet model) has full variant coverage

#### Haiku Family
- `cc/claude-haiku-4-5-20251001` - base + 6 variants ✓

**HAIKU VERIFICATION**: ✓ Pass - the sole haiku model has full variant coverage

## Conclusion

**ACCEPTANCE CRITERION MET**: Effort variants exist for all three named families:
- **Opus**: ✓ (opus-4-8 and opus-4-7 have full effort variants)
- **Sonnet**: ✓ (sonnet-4-6 has full effort variants)
- **Haiku**: ✓ (haiku-4-5-20251001 has full effort variants)

Note: Some older/alternate versions (opus-4-6, opus-4-5-20251101, sonnet-4-5-20250929) don't have variants because they are not listed in `CC_BASE_MODELS` in the patch source. This is by design - the patch only targets the 4 primary base models in the live catalog anchor.

## Full Model List

All 31 cc models returned by `/v1/models` (sorted):
```
cc/claude-haiku-4-5-20251001
cc/claude-haiku-4-5-20251001-high
cc/claude-haiku-4-5-20251001-low
cc/claude-haiku-4-5-20251001-max
cc/claude-haiku-4-5-20251001-medium
cc/claude-haiku-4-5-20251001-none
cc/claude-haiku-4-5-20251001-xhigh
cc/claude-opus-4-5-20251101
cc/claude-opus-4-6
cc/claude-opus-4-7
cc/claude-opus-4-7-high
cc/claude-opus-4-7-low
cc/claude-opus-4-7-max
cc/claude-opus-4-7-medium
cc/claude-opus-4-7-none
cc/claude-opus-4-7-xhigh
cc/claude-opus-4-8
cc/claude-opus-4-8-high
cc/claude-opus-4-8-low
cc/claude-opus-4-8-max
cc/claude-opus-4-8-medium
cc/claude-opus-4-8-none
cc/claude-opus-4-8-xhigh
cc/claude-sonnet-4-5-20250929
cc/claude-sonnet-4-6
cc/claude-sonnet-4-6-high
cc/claude-sonnet-4-6-low
cc/claude-sonnet-4-6-max
cc/claude-sonnet-4-6-medium
cc/claude-sonnet-4-6-none
cc/claude-sonnet-4-6-xhigh
```