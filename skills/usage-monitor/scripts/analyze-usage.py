#!/usr/bin/env python3
"""
analyze_usage.py - Analyze Cursor dashboard CSV usage exports.
Compatible with Python 3.8+ on Linux, macOS, and Windows.
"""

import os
import sys
import csv
import argparse
from datetime import datetime
from collections import defaultdict
from typing import Dict, Any

# Ensure UTF-8 output even if stdout encoding is ASCII/Latin-1
if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8")


CURSOR_RATES = {
    "cursor-grok-4.6-high": {"input": 2.0, "cache_read": 0.5, "output": 6.0},
    "cursor-grok-4.6-high-fast": {"input": 4.0, "cache_read": 1.0, "output": 12.0},
    "cursor-grok-4.5-high": {"input": 2.0, "cache_read": 0.5, "output": 6.0},
    "cursor-grok-4.5-high-fast": {"input": 4.0, "cache_read": 1.0, "output": 18.0},
    "composer-2.5-fast": {"input": 3.0, "cache_read": 0.5, "output": 15.0},
    "auto": {"input": 2.0, "cache_read": 0.5, "output": 6.0},
}

def get_model_rate(model_name: str) -> Dict[str, float]:
    return CURSOR_RATES.get(model_name, {"input": 3.0, "cache_read": 0.3, "output": 15.0})

def get_model_source(model_name: str) -> str:
    m = model_name.lower()
    if m.startswith("cursor-grok") or m.startswith("composer"):
        return "Cursor"
    elif m.startswith("claude"):
        return "Anthropic"
    elif m.startswith("gpt"):
        return "OpenAI"
    elif m.startswith("gemini"):
        return "Google"
    return "Other"

def cost_at_rates(in_tok: int, cr_tok: int, out_tok: int, rates: Dict[str, float]) -> float:
    return (in_tok * rates["input"] + cr_tok * rates["cache_read"] + out_tok * rates["output"]) / 1_000_000.0

def parse_args():
    parser = argparse.ArgumentParser(description="Analyze Cursor usage CSV exports.")
    parser.add_argument("csv_path", help="Path to exported usage CSV file")
    parser.add_argument("--date-from", help="Start date (YYYY-MM-DD)")
    parser.add_argument("--date-to", help="End date (YYYY-MM-DD)")
    parser.add_argument("--model-breakdown", action="store_true", help="Show per-model breakdown")
    parser.add_argument("--daily", action="store_true", help="Show daily breakdown")
    return parser.parse_args()

def main():
    args = parse_args()
    if not os.path.exists(args.csv_path):
        print(f"Error: CSV file not found at {args.csv_path}")
        sys.exit(1)

    with open(args.csv_path, mode="r", encoding="utf-8-sig") as f:
        reader = csv.DictReader(f)
        rows = list(reader)

    if not rows:
        print("CSV is empty.")
        return

    tot_in, tot_cr, tot_out = 0, 0, 0
    cost_list, cost_od = 0.0, 0.0
    model_stats = defaultdict(lambda: {"count": 0, "in": 0, "cr": 0, "out": 0, "cost": 0.0})
    daily_stats = defaultdict(lambda: {"count": 0, "in": 0, "cr": 0, "out": 0, "cost": 0.0})

    filtered_count = 0
    for r in rows:
        dt_str = r.get("Date", "").split("T")[0]
        if args.date_from and dt_str < args.date_from:
            continue
        if args.date_to and dt_str > args.date_to:
            continue

        filtered_count += 1
        rin = int(r.get("Input (w/o Cache Write)") or 0)
        rcr = int(r.get("Cache Read") or 0)
        rout = int(r.get("Output Tokens") or 0)
        model = r.get("Model") or "unknown"
        kind = r.get("Kind") or ""
        cost_str = r.get("Cost") or ""

        rates = get_model_rate(model)
        item_cost = cost_at_rates(rin, rcr, rout, rates)

        tot_in += rin
        tot_cr += rcr
        tot_out += rout
        cost_list += item_cost

        if kind == "On-Demand" and cost_str and cost_str not in ("Included", "Free"):
            try:
                cost_od += float(cost_str)
            except ValueError:
                pass

        m = model_stats[model]
        m["count"] += 1
        m["in"] += rin
        m["cr"] += rcr
        m["out"] += rout
        m["cost"] += item_cost

        d = daily_stats[dt_str]
        d["count"] += 1
        d["in"] += rin
        d["cr"] += rcr
        d["out"] += rout
        d["cost"] += item_cost

    print(f"📊 Usage Report ({filtered_count} requests)")
    print(f"Input tokens (no cache): {tot_in:,}")
    print(f"Cache read tokens:       {tot_cr:,}")
    print(f"Output tokens:           {tot_out:,}")
    print(f"Total tokens:            {(tot_in + tot_cr + tot_out):,}\n")
    print(f"Cost at published rates: ${cost_list:,.2f}")
    print(f"On-demand charges:       ${cost_od:,.2f}\n")

    if args.model_breakdown or not args.daily:
        print("── Model Breakdown ──")
        for m_name, s in sorted(model_stats.items(), key=lambda x: x[1]["cost"], reverse=True):
            tot_m_tok = s["in"] + s["cr"] + s["out"]
            source = get_model_source(m_name)
            print(f"  {m_name:<30} {s['count']:>4} req | {tot_m_tok:>11,} tok | ${s['cost']:>7.2f} | {source}")
        print()

    if args.daily:
        print("── Daily Breakdown ──")
        for day, s in sorted(daily_stats.items()):
            tot_d_tok = s["in"] + s["cr"] + s["out"]
            print(f"  {day} | {s['count']:>4} req | {tot_d_tok:>11,} tok | ${s['cost']:>7.2f}")
        print()

if __name__ == "__main__":
    main()
