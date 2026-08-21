#!/usr/bin/env python3
"""
analyze_transcript.py - Decompose session transcripts into per-component token and cost attribution.
Compatible with Python 3.8+ on Linux, macOS, and Windows.
"""

import os
import sys
import json
import glob
import math
import argparse
from typing import Dict, List, Any, Optional

# Ensure UTF-8 output even if stdout encoding is ASCII/Latin-1
if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8")


RATES = {
    "grok-4.6": {"input": 2.0, "output": 6.0},
    "grok-4.6-fast": {"input": 4.0, "output": 12.0},
    "grok-4.5": {"input": 2.0, "output": 6.0},
    "grok-4.5-fast": {"input": 4.0, "output": 18.0},
    "composer-2.5": {"input": 0.50, "output": 2.50},
    "gemini-3.7-flash": {"input": 0.50, "output": 1.50},
    "claude-3.7-sonnet": {"input": 3.0, "output": 15.0},
}

def token_count(text: Any) -> int:
    if not text:
        return 0
    return math.ceil(len(str(text)) / 4)

def cost(tokens: int, per_m: float) -> float:
    return round(tokens * per_m / 1_000_000.0, 4)

def parse_args():
    parser = argparse.ArgumentParser(description="Analyze Cursor session transcripts for token & cost overhead.")
    parser.add_argument("transcript_path", nargs="?", help="Path to transcript JSONL file")
    parser.add_argument("--rules-dir", default="", help="Directory containing .mdc rules")
    parser.add_argument("--skills-dir", default="", help="Directory containing SKILL.md skills")
    parser.add_argument("--exchange", type=int, default=-1, help="Target specific exchange index (default: all)")
    parser.add_argument("--model-rate", default="gemini-3.7-flash", help="Model pricing profile")
    parser.add_argument("--full", action="store_true", help="Print detailed exchange dump")
    parser.add_argument("--overhead-only", action="store_true", help="Print only overhead flags & summary")
    return parser.parse_args()

def find_default_transcript() -> Optional[str]:
    patterns = [
        os.path.expanduser("~/.cursor/projects/*/agent-transcripts/*/*.jsonl"),
        os.path.expanduser("~/.cursor/projects/*/agent-transcripts/*.jsonl"),
        ".cursor/agent-transcripts/*/*.jsonl",
        ".cursor/agent-transcripts/*.jsonl",
    ]
    matches = []
    for p in patterns:
        matches.extend(glob.glob(p))
    if matches:
        matches.sort(key=os.path.getmtime, reverse=True)
        return matches[0]
    return None

def main():
    args = parse_args()
    transcript_path = args.transcript_path or find_default_transcript()
    if not transcript_path or not os.path.exists(transcript_path):
        print(f"Error: Transcript file not found: {transcript_path}")
        sys.exit(1)

    rate = RATES.get(args.model_rate, RATES.get("gemini-3.7-flash", {"input": 1.0, "output": 3.0}))

    try:
        with open(transcript_path, "r", encoding="utf-8") as f:
            lines = f.readlines()
    except Exception as e:
        print(f"Error reading transcript: {e}")
        sys.exit(1)

    events = []
    for line in lines:
        line = line.strip()
        if not line:
            continue
        try:
            events.append(json.loads(line))
        except Exception:
            continue

    # Load active rules
    loaded_rules = []
    if args.rules_dir and os.path.exists(args.rules_dir):
        for root, _, files in os.walk(args.rules_dir):
            for file in files:
                if file.endswith(".mdc"):
                    fpath = os.path.join(root, file)
                    try:
                        with open(fpath, "r", encoding="utf-8") as rf:
                            content = rf.read()
                            if "alwaysApply: true" in content:
                                loaded_rules.append(fpath)
                    except Exception:
                        pass

    # Load active skills
    loaded_skills = []
    if args.skills_dir and os.path.exists(args.skills_dir):
        for root, _, files in os.walk(args.skills_dir):
            for file in files:
                if file == "SKILL.md":
                    loaded_skills.append(os.path.join(root, file))

    print("━━━ Request Analysis [Transcript Estimated] ━━━")
    print(f"Transcript: {transcript_path}")
    print(f"Model: {args.model_rate} (${rate['input']}/M in, ${rate['output']}/M out)\n")

    # Group into exchanges
    exchanges = []
    curr_exch = None
    exch_idx = 0

    for ev in events:
        role = ev.get("role")
        if role == "user":
            if curr_exch is not None:
                exchanges.append(curr_exch)
                exch_idx += 1
            curr_exch = {"user": ev, "assistant": "", "tool_calls": [], "tool_results": [], "index": exch_idx}
        elif role == "assistant":
            if curr_exch is None:
                curr_exch = {"user": None, "assistant": "", "tool_calls": [], "tool_results": [], "index": exch_idx}
            msg = ev.get("message", {})
            content = msg.get("content", [])
            for item in content:
                itype = item.get("type")
                if itype == "tool_use":
                    curr_exch["tool_calls"].append(item)
                elif itype == "text":
                    curr_exch["assistant"] += item.get("text", "")
        elif ev.get("type") == "tool_result":
            if curr_exch is not None:
                curr_exch["tool_results"].append(ev)

    if curr_exch is not None:
        exchanges.append(curr_exch)

    print(f"{len(exchanges)} exchanges found\n")

    sys_prompt_tokens = 2000
    rule_tokens = len(loaded_rules) * 400
    skill_tokens = len(loaded_skills) * 500

    print("── Session overhead (per exchange baseline) ──")
    print(f"System prompt:      {sys_prompt_tokens:,} tokens  (${cost(sys_prompt_tokens, rate['input']):.4f})")
    print(f"AlwaysApply rules:  {rule_tokens:,} tokens  (${cost(rule_tokens, rate['input']):.4f}) — {len(loaded_rules)} rules")
    print(f"Loaded skills:      {skill_tokens:,} tokens  (${cost(skill_tokens, rate['input']):.4f}) — {len(loaded_skills)} skills\n")

    total_in_all = 0
    total_out_all = 0

    for exch in exchanges:
        if args.exchange >= 0 and exch["index"] != args.exchange:
            continue

        u_text = ""
        if exch["user"]:
            u_content = exch["user"].get("message", {}).get("content", [])
            for c in u_content:
                if c.get("type") == "text":
                    u_text += c.get("text", "")

        u_tokens = token_count(u_text)
        a_tokens = token_count(exch["assistant"])
        t_call_tokens = sum(token_count(json.dumps(tc)) for tc in exch["tool_calls"])
        t_res_tokens = sum(token_count(tr.get("content", "")) for tr in exch["tool_results"])

        exch_in = sys_prompt_tokens + rule_tokens + skill_tokens + u_tokens + t_call_tokens + t_res_tokens
        total_in_all += exch_in
        total_out_all += a_tokens

        if not args.overhead_only:
            print(f"━━━ Exchange {exch['index']} ━━━")
            print(f"  User input:     {u_tokens:,} tokens  (${cost(u_tokens, rate['input']):.4f})")
            print(f"  Tool calls:     {len(exch['tool_calls'])} calls (~{t_call_tokens:,} tokens, ${cost(t_call_tokens, rate['input']):.4f})")
            print(f"  Assistant out:  {a_tokens:,} tokens  (${cost(a_tokens, rate['output']):.4f})")
            print(f"  Exchange input total: {exch_in:,} tokens (${cost(exch_in, rate['input']):.4f})\n")

    total_cost_all = cost(total_in_all, rate["input"]) + cost(total_out_all, rate["output"])
    print("── Total Session Attribution ──")
    print(f"Input:  {total_in_all:,} tokens (${cost(total_in_all, rate['input']):.4f})")
    print(f"Output: {total_out_all:,} tokens (${cost(total_out_all, rate['output']):.4f})")
    print(f"Combined Estimated Spend: ${total_cost_all:.4f}")

if __name__ == "__main__":
    main()
