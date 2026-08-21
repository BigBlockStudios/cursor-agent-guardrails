---
name: usage-monitor
description: Reads Cursor account usage metrics from the official dashboard API and OpenRouter account metrics from the OpenRouter API. Provides per-request cost breakdowns, cache savings reports, and differentiates Cursor-provided models from external provider models. Use when the user asks about their usage, billing, cost breakdown, remaining credits, or wants to check model pricing.
---

# Usage Monitor

This skill reads live usage data from Cursor and OpenRouter accounts. Use it whenever the user asks about billing, remaining credits, usage, cost breakdown, or model pricing.

## Quick Reference

| Source | What it provides | How to read |
|--------|-----------------|-------------|
| Cursor Dashboard | Plan pool remaining, on-demand spend, per-model breakdown | [cursor.com/dashboard/spending](https://cursor.com/dashboard/spending) and CSV export from [cursor.com/dashboard/usage](https://cursor.com/dashboard/usage) |
| OpenRouter API | Per-model spend, token counts, rate limits | OpenRouter API key in env or config |

## Cursor Usage

### Official dashboard

The authoritative source for Cursor plan usage is the Spending tab at:

**[cursor.com/dashboard/spending](https://cursor.com/dashboard/spending)**

It shows real-time usage for both pools, remaining allowance, and on-demand charges. Sign in with the same Cursor account the editor uses.

### Usage CSV export

For per-request granular data, export from:

**[cursor.com/dashboard/usage](https://cursor.com/dashboard/usage)**

Select a date range and click Export CSV. The CSV has columns:

```
Date,Cloud Agent ID,Automation ID,Kind,Model,Max Mode,Input (w/ Cache Write),Input (w/o Cache Write),Cache Read,Output Tokens,Total Tokens,Cost
```

Parse the `Kind` column to distinguish:
- `Included` — covered by plan
- `On-Demand` — billed at per-token rates
- `Free` — no charge
- `Errored, No Charge` — failed request

### Plan pool semantics

Two separate pools:

| Pool | Models | Pro plan | How to track |
|------|--------|----------|-------------|
| Cursor Models | Grok 4.6, Grok 4.5, Composer 2.5 | "Generous included usage" (cap undisclosed) | Dashboard Spending tab |
| Other Models | Third-party (Claude, GPT, Gemini, etc.) | $20 included allowance | Dashboard Spending tab |

### Differentiating Cursor vs external models

Check the model name:

| Pattern | Provider | Notes |
|---------|----------|-------|
| `cursor-grok-*` | Cursor (first-party) | Billed through Cursor plan pools |
| `composer-*` | Cursor (first-party) | Same |
| `claude-*` | Anthropic | Billed through Other Models pool |
| `gpt-*` | OpenAI | Billed through Other Models pool |
| `gemini-*` | Google | Billed through Other Models pool |
| Any model with `-high` suffix | Any | High reasoning effort mode |
| Any model with `-fast` suffix | Any | Fast mode (2x+ pricing) |

## OpenRouter Usage

### API endpoint

```
GET https://openrouter.ai/api/v1/auth/key
Authorization: Bearer <key>
```

Response includes `limits.usage` (current cycle usage in credits) and `limits.max_usage` (cycle limit).

### Usage history

```
GET https://openrouter.ai/api/v1/usage
Authorization: Bearer <key>
```

Returns per-request usage with model, tokens, and cost. Supports date range filtering with `start_date` and `end_date` query params.

### Key cost fields

OpenRouter response cost is in USD already. The `usage` field contains:
- `prompt_tokens`
- `completion_tokens`
- `total_cost` (in USD)

## Published Cursor Model Pricing (per million tokens)

| Model | Input | Cache Read | Output |
|-------|-------|-----------|--------|
| Grok 4.6 | $2.00 | $0.50 | $6.00 |
| Grok 4.6 Fast | $4.00 | $1.00 | $12.00 |
| Grok 4.5 | $2.00 | $0.50 | $6.00 |
| Grok 4.5 Fast | $4.00 | $1.00 | $18.00 |
| Composer 2.5 | $0.50 | $0.20 | $2.50 |
| Composer 2.5 Fast | $3.00 | $0.50 | $15.00 |

Cache write pricing (when applicable): same as Input rate × 1.25.

## Cost Calculation Formula

```
cost = (input_tokens * input_rate + cache_read_tokens * cache_read_rate + output_tokens * output_rate) / 1,000,000
```

For cache savings:
```
savings = cache_read_tokens * (input_rate - cache_read_rate) / 1,000,000
```

## Usage Output Template

When presenting usage data, use this format and always specify whether metrics are concrete or estimated:

```
📊 Usage Report — [period] (Data Source: [Concrete API | CSV Export | Estimated])

Plan: Pro ($20/mo)
Cursor Models pool: [X]% remaining  (or "Exhausted" / "Not shown")
Other Models pool: $[X] / $20 remaining

── Top models this period [Concrete API] ──
cursor-grok-4.6-high:   45.3M tokens, $32.17
cursor-grok-4.6-high-fast:  3.8M tokens, $5.44
cursor-grok-4.5-high:  152.1M tokens, $108.04

── On-demand charges [Concrete API] ──
$40.22 across 38 requests

── OpenRouter charges [Concrete API] ──
Total Account Spend: $2.3739 across 2 keys
```

## Scripts

For automated usage analysis and OpenRouter balance checking:
- **OpenRouter Account & Usage**: `python3 scripts/read-openrouter.py` (looks up API key in `OPENROUTER_API_KEY`, CLI flag `--api-key`, or stored config in `~/.config/openrouter/key.json`).
  - To save a key once: `python3 scripts/read-openrouter.py --set-key <YOUR_KEY>`
- **Cursor CSV Analyzer**: `python3 scripts/analyze-usage.py <path_to_csv>`
- PowerShell variants also maintained in `scripts/*.ps1` for Windows environments.