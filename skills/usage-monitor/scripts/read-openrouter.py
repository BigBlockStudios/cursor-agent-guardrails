#!/usr/bin/env python3
"""
read_openrouter.py - Read OpenRouter API usage, balance, and key status.
Resolves API key from args, env, or ~/.config/openrouter/key.json / ~/.openrouter-key.
Compatible with Python 3.8+ on Linux, macOS, and Windows.
"""

import os
import sys
import json
import argparse
import urllib.request
import urllib.error
from typing import Optional, Dict, Any

# Ensure UTF-8 output even if stdout encoding is ASCII/Latin-1
if hasattr(sys.stdout, "reconfigure"):
    sys.stdout.reconfigure(encoding="utf-8")


CONFIG_PATHS = [
    os.path.expanduser("~/.cursor/openrouter-key.json"),
    os.path.expanduser("~/.openrouter_key"),
    os.path.expanduser("~/.openrouter-key"),
    os.path.expanduser("~/.config/openrouter/key.json"),
    os.path.expanduser("~/.config/openrouter/credentials.json"),
]

def load_stored_key() -> Optional[str]:
    for p in CONFIG_PATHS:
        if os.path.exists(p):
            try:
                with open(p, "r", encoding="utf-8") as f:
                    content = f.read().strip()
                    if content.startswith("{"):
                        data = json.loads(content)
                        return data.get("api_key") or data.get("key") or data.get("token")
                    elif content:
                        return content
            except Exception:
                pass
    return None

def save_stored_key(api_key: str) -> str:
    # Try preferred locations in order
    for target_path in CONFIG_PATHS:
        try:
            parent = os.path.dirname(target_path)
            if parent:
                os.makedirs(parent, exist_ok=True)
            with open(target_path, "w", encoding="utf-8") as f:
                json.dump({"api_key": api_key.strip()}, f, indent=2)
            try:
                os.chmod(target_path, 0o600)
            except Exception:
                pass
            return target_path
        except Exception:
            continue
    raise PermissionError("Could not write key to any candidate configuration path.")

def get_api_key(cli_key: Optional[str]) -> Optional[str]:
    if cli_key:
        return cli_key.strip()
    
    env_key = os.environ.get("OPENROUTER_API_KEY") or os.environ.get("OPENROUTER_KEY")
    if env_key:
        return env_key.strip()

    stored = load_stored_key()
    if stored:
        return stored.strip()

    return None

def api_request(url: str, api_key: str, params: Optional[Dict[str, Any]] = None) -> Dict[str, Any]:
    if params:
        query_string = urllib.parse.urlencode(params)
        url = f"{url}?{query_string}"
    
    req = urllib.request.Request(
        url,
        headers={
            "Authorization": f"Bearer {api_key}",
            "Content-Type": "application/json",
            "User-Agent": "Cursor-AgentGuardrails/1.0"
        },
        method="GET"
    )
    with urllib.request.urlopen(req, timeout=15) as resp:
        return json.loads(resp.read().decode("utf-8"))

def parse_args():
    parser = argparse.ArgumentParser(description="Query OpenRouter account balance and usage.")
    parser.add_argument("--api-key", help="OpenRouter API key (optional if saved or in env)")
    parser.add_argument("--set-key", help="Save OpenRouter API key to user config (~/.config/openrouter/key.json)")
    parser.add_argument("--limit", type=int, default=15, help="Number of recent requests to display")
    parser.add_argument("--end-date", help="Filter by end date (YYYY-MM-DD)")
    return parser.parse_args()

def main():
    args = parse_args()

    if args.set_key:
        saved_path = save_stored_key(args.set_key)
        print(f"✅ OpenRouter API key securely saved to {saved_path}")
        return

    api_key = get_api_key(args.api_key)

    if not api_key:
        print("⚠️ No OpenRouter API key found.")
        print("To configure, do one of:")
        print("  1. Pass key via command line: python3 read_openrouter.py --set-key <your-key>")
        print("  2. Set environment variable: export OPENROUTER_API_KEY=\"sk-or-...\"")
        print("  3. Create ~/.config/openrouter/key.json with {\"api_key\": \"sk-or-...\"}")
        sys.exit(1)

    print("📊 Connecting to OpenRouter API...")
    try:
        key_data = api_request("https://openrouter.ai/api/v1/auth/key", api_key)
        data = key_data.get("data", {})
        label = data.get("label", "Default Key")
        usage = data.get("usage", 0.0)
        limit = data.get("limit")
        limit_remaining = data.get("limit_remaining")
        is_free_tier = data.get("is_free_tier", False)

        print(f"\n🔑 Key Label: {label}")
        print(f"💰 Account Usage: ${usage:.4f}")
        if limit is not None:
            print(f"💳 Credit Limit: ${limit:.4f}")
        if limit_remaining is not None:
            print(f"⚡ Remaining Credits: ${limit_remaining:.4f}")
        if is_free_tier:
            print("ℹ️ Free tier account")

    except urllib.error.HTTPError as e:
        print(f"❌ OpenRouter API request failed (HTTP {e.code}): {e.reason}")
        if e.code == 401:
            print("Please verify that your OpenRouter API key is valid.")
        sys.exit(1)
    except Exception as e:
        print(f"❌ Error connecting to OpenRouter: {e}")
        sys.exit(1)

    # Fetch recent usage if endpoint available
    try:
        params = {"limit": args.limit}
        if args.end_date:
            params["end_date"] = args.end_date
        usage_data = api_request("https://openrouter.ai/api/v1/generation", api_key, params)
        gens = usage_data.get("data", [])
        if gens:
            print(f"\n── Recent Activity (Last {len(gens)} calls) ──")
            for g in gens:
                created = g.get("created_at", "")[:19].replace("T", " ")
                model = g.get("model", "unknown")
                tok_in = g.get("tokens_prompt", 0)
                tok_out = g.get("tokens_completion", 0)
                cost = g.get("total_cost", 0.0)
                print(f"  {created} | {model:<32} | +{tok_in:>6} in / +{tok_out:>5} out | ${cost:>7.4f}")
    except Exception:
        # Generation endpoint may differ depending on tier/permissions
        pass

if __name__ == "__main__":
    main()
