import argparse
import json
import os
import re
import sqlite3
import tempfile
from collections import defaultdict


FIELD_RE = re.compile(r'(\w+(?:\.\w+)*)=(?:"([^"]*)"|([^\s]+))')


def expand_path(path):
    return os.path.expandvars(os.path.expanduser(path))


def parse_event(body):
    values = {}
    for key, quoted, bare in FIELD_RE.findall(body or ""):
        values[key] = quoted if quoted != "" else bare
    if values.get("event.name") != "codex.sse_event":
        return None
    if values.get("event.kind") != "response.completed":
        return None
    try:
        return {
            "conversation_id": values.get("conversation.id", ""),
            "timestamp": values.get("event.timestamp", ""),
            "model": values.get("slug") or values.get("model") or "unknown",
            "input": int(values.get("input_token_count", "0")),
            "cached": int(values.get("cached_token_count", "0")),
            "output": int(values.get("output_token_count", "0")),
            "reasoning": int(values.get("reasoning_token_count", "0")),
            "tool": int(values.get("tool_token_count", "0")),
        }
    except ValueError:
        return None


def load_config(path):
    with open(path, "r", encoding="utf-8") as f:
        return json.load(f)


def price_for(model, prices):
    if model in prices:
        return prices[model]
    lowered = model.lower()
    for key, price in prices.items():
        if lowered.startswith(key.lower()):
            return price
    return None


def state_db_path_from_log_path(log_path):
    return os.path.join(os.path.dirname(log_path), "state_5.sqlite")


def read_thread_state_tokens(log_path):
    state_path = state_db_path_from_log_path(log_path)
    result = {
        "stateDbPath": state_path,
        "latestThreadId": None,
        "latestThreadTitle": None,
        "latestThreadTokens": 0,
        "allThreadTokens": 0,
    }
    if not os.path.exists(state_path):
        return result

    conn = sqlite3.connect(f"file:{state_path}?mode=ro", uri=True)
    try:
        row = conn.execute(
            """
            select id, title, coalesce(tokens_used, 0)
            from threads
            order by coalesce(updated_at_ms, updated_at * 1000, 0) desc
            limit 1
            """
        ).fetchone()
        if row:
            result["latestThreadId"] = row[0]
            result["latestThreadTitle"] = row[1]
            result["latestThreadTokens"] = int(row[2] or 0)

        total = conn.execute("select coalesce(sum(tokens_used), 0) from threads").fetchone()[0]
        result["allThreadTokens"] = int(total or 0)
        return result
    finally:
        conn.close()


def calculate(config):
    db_path = expand_path(config["codexLogPath"])
    prices = config.get("pricePerMillionUsd", {})
    usd_to_cny = float(config.get("usdToCny", 7.25))

    result = {
        "dbPath": db_path,
        "events": 0,
        "input": 0,
        "cached": 0,
        "output": 0,
        "reasoning": 0,
        "totalTokens": 0,
        "displayTokens": 0,
        "displayTokenSource": config.get("tokenDisplaySource", "completionUsage"),
        "stateTokens": {},
        "billableInput": 0,
        "billableOutput": 0,
        "nonCachedInputPlusOutput": 0,
        "usd": 0.0,
        "cny": 0.0,
        "models": {},
        "warnings": [],
    }

    if not os.path.exists(db_path):
        result["warnings"].append(f"Codex log database not found: {db_path}")
        return result

    state_tokens = read_thread_state_tokens(db_path)
    result["stateTokens"] = state_tokens

    source_conn = sqlite3.connect(db_path)
    tmp_fd, tmp_path = tempfile.mkstemp(suffix=".sqlite")
    os.close(tmp_fd)
    conn = sqlite3.connect(tmp_path)
    try:
        source_conn.backup(conn)
        source_conn.close()
        rows = conn.execute(
            """
            select feedback_log_body
            from logs
            where target in ('codex_otel.trace_safe', 'codex_otel.log_only')
              and feedback_log_body like 'event.name="codex.sse_event" event.kind=response.completed%'
            order by id
            """
        )

        seen = set()
        by_model = defaultdict(lambda: {
            "events": 0,
            "input": 0,
            "cached": 0,
            "output": 0,
            "reasoning": 0,
            "usd": 0.0,
            "cny": 0.0,
        })

        for (body,) in rows:
            event = parse_event(body)
            if not event:
                continue
            if event["input"] == 0 and event["cached"] == 0 and event["output"] == 0 and event["reasoning"] == 0:
                continue
            dedupe_key = (
                event["conversation_id"],
                event["timestamp"],
                event["model"],
                event["input"],
                event["cached"],
                event["output"],
                event["reasoning"],
            )
            if dedupe_key in seen:
                continue
            seen.add(dedupe_key)

            model = event["model"]
            model_price = price_for(model, prices)
            if model_price:
                billable_input = max(event["input"] - event["cached"], 0)
                billable_output = event["output"] + event["reasoning"]
                usd = (
                    billable_input * float(model_price["input"])
                    + event["cached"] * float(model_price["cachedInput"])
                    + billable_output * float(model_price["output"])
                ) / 1_000_000
            else:
                usd = 0.0
                result["warnings"].append(f"No price configured for model: {model}")

            item = by_model[model]
            item["events"] += 1
            item["input"] += event["input"]
            item["cached"] += event["cached"]
            item["output"] += event["output"]
            item["reasoning"] += event["reasoning"]
            item["billableInput"] = item.get("billableInput", 0) + max(event["input"] - event["cached"], 0) + event["cached"]
            item["billableOutput"] = item.get("billableOutput", 0) + event["output"] + event["reasoning"]
            item["nonCachedInputPlusOutput"] = item.get("nonCachedInputPlusOutput", 0) + max(event["input"] - event["cached"], 0) + event["output"] + event["reasoning"]
            item["usd"] += usd
            item["cny"] += usd * usd_to_cny

        result["models"] = dict(sorted(by_model.items()))
        for item in result["models"].values():
            result["events"] += item["events"]
            result["input"] += item["input"]
            result["cached"] += item["cached"]
            result["output"] += item["output"]
            result["reasoning"] += item["reasoning"]
            result["billableInput"] += item.get("billableInput", 0)
            result["billableOutput"] += item.get("billableOutput", 0)
            result["nonCachedInputPlusOutput"] += item.get("nonCachedInputPlusOutput", 0)
            result["usd"] += item["usd"]
            result["cny"] += item["cny"]

        result["totalTokens"] = result["input"] + result["output"] + result["reasoning"]
        source = result["displayTokenSource"]
        if source == "latestThreadState":
            result["displayTokens"] = state_tokens["latestThreadTokens"]
        elif source == "allThreadState":
            result["displayTokens"] = state_tokens["allThreadTokens"]
        else:
            result["displayTokens"] = result["totalTokens"]
        result["warnings"] = sorted(set(result["warnings"]))
        return result
    finally:
        conn.close()
        try:
            os.remove(tmp_path)
        except OSError:
            pass


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--config", required=True)
    args = parser.parse_args()
    print(json.dumps(calculate(load_config(args.config)), ensure_ascii=False))


if __name__ == "__main__":
    main()
