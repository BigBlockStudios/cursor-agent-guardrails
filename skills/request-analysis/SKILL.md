---
name: request-analysis
description: Analyzes session transcripts to attribute token usage and cost to specific components — system prompt, rules, skills, context files, conversation history, and user instructions. Identifies unnecessary or bloated context injection. Use when the user wants to understand what drove token consumption in a session, audit rule/skill efficiency, or optimize prompt size.
---

# Request Analysis

This skill decomposes a session transcript (JSONL) into per-component token and cost attribution. Use it to audit how much overhead rules, skills, context files, and conversation history add to every request.

## What to Analyze

Each entry in a session transcript (`agent-transcripts/<uuid>.jsonl`) captures a full exchange:

- User message + attached context (files, rules, skills, terminal output)
- System prompt (which includes active rules and skills)
- Assistant response (tokens generated)
- Tool calls and their results (files read, commands run, etc.)

The goal is to attribute every input token to one of:

| Component | What it includes | How to estimate |
|-----------|-----------------|-----------------|
| **System prompt** | Cursor base system prompt + all `alwaysApply` rules + loaded skills | Known base size (~2K tokens) + count of active `.mdc` rule files (~300-800 tokens each) + loaded skill SKILL.md content |
| **User instructions** | What the user typed in the chat box | Count from the transcript message body |
| **Attached files** | Files the user @-mentioned or the agent read via tools | Sum the sizes of all files referenced in the exchange |
| **Conversation history** | Prior exchanges in the same session | All previous user + assistant message pairs, truncated to context window |
| **Rules/skills overhead** | Rule files loaded by file pattern or alwaysApply that were irrelevant to the task | Identify loaded rules that were not used in the reasoning or response |
| **Tool results** | Output from tool calls (Grep, Read, Shell, etc.) | Track from tool call/result pairs in the transcript |

## Analysis Procedure

### Step 1: Load the transcript

```
Transcript path: .cursor/agent-transcripts/<uuid>.jsonl
```

Read the JSONL file. Each line is a JSON event. Filter for:
- `type: "user_message"` — user input
- `type: "assistant_message"` — model response
- `type: "tool_call"` / `type: "tool_result"` — tool usage

### Step 2: Measure the active rule set

List all `.mdc` files in `.cursor/rules/`. For each, note:
- `alwaysApply: true` means it loads on every session
- `globs: **/*.ts` means it loads only when matching files are in context

Estimate each rule's token cost at roughly 300-800 tokens per file (frontmatter + body).

### Step 3: Attribute tokens per exchange

For each exchange in the transcript:

```
System prompt:              2,000 tokens (baseline)
Active rules (alwaysApply):   1,200 tokens (3 rules × 400)
Loaded skills:                 800 tokens (usage-monitor)
User message:                  450 tokens
Attached files (context):    5,200 tokens (3 files)
Conversation history:       12,000 tokens (6 prior exchanges)
────────────────────────────────
Total input:                21,650 tokens
```

### Step 4: Flag unnecessary overhead

Look for:

- **Rules loaded but never referenced in the response** — the agent had the rule text but did not act on it. Mark as candidate for removal or pattern scoping.
- **Large context files included but only a small portion used** — the user @-mentioned a large file but the agent only needed a few lines.
- **Skills loaded but not invoked** — a skill was in context but its instructions were not followed.
- **Conversation history growing stale** — multiple prior exchanges with no relevance to the current question.

### Step 5: Compute cost attribution

Use the pricing from [usage-monitor](../usage-monitor/SKILL.md) (or the model used in the session). Cost is:

```
component_cost = component_tokens × model_input_rate / 1,000,000
```

## Output Template

Present findings in this format and clearly mark estimated components:

```
━━━ Request Analysis — exchange N [Transcript Estimated] ━━━

Input tokens by source [Estimated from transcript characters]:
  System prompt:              2,000  ($0.0040)  — baseline
  alwaysApply rules:          1,200  ($0.0024)  — model-transparency, usage-reporting
  Loaded skills:                800  ($0.0016)  — usage-monitor (not used this exchange)
  User instructions:            450  ($0.0009)
  Attached files:             5,200  ($0.0104)  — 3 files
  Conversation history:      12,000  ($0.0240)  — 6 prior exchanges
  Tool results:               3,500  ($0.0070)  — 4 tool calls
─────────────────────────────────────────
Total input [Estimated]:     25,150  ($0.0503)
Total output [Estimated]:     1,200  ($0.0072)  (output rate: $6/M)
─────────────────────────────────────────
Combined [Estimated]:                ($0.0575)

Overhead flags:
  ⚠️ usage-monitor skill: 800 tokens loaded but not used this exchange
  ⚠️ rules/rules.mdc: 400 tokens loaded but not referenced in response
  ⚠️ Attached "src/main.ts" (2,100 tokens): only 120 lines referenced

Savings opportunity: ~1,200 tokens ($0.0024) per exchange by scoping unused rules
```

## Iterative Improvement

This is a training skill. As you use it, log patterns:

| Pattern | Action |
|---------|--------|
| A rule loads on every session but is never actionable | Move to file-specific globs or remove |
| A skill description triggers load but the task doesn't need it | Narrow the skill description keywords |
| Large files consistently referenced with small portions used | Ask user to paste relevant excerpts instead |
| Conversation history carries irrelevant exchanges | Suggest a new chat thread |

Keep a running note in `.cursor/skills/request-analysis/learnings.md` for patterns you discover.

## Scripts

For automated transcript analysis, use the Python tool:
- `python3 scripts/analyze-transcript.py` (Linux / macOS / WSL)
- Options: `--exchange N`, `--overhead-only`, `--model-rate <profile>`
- PowerShell script also preserved at [scripts/analyze-transcript.ps1](scripts/analyze-transcript.ps1) for Windows environments.