#!/usr/bin/env python3
"""Exercise the unmodified official API; never implements serving or routing."""

import argparse
import json
from pathlib import Path
import subprocess
import time
import urllib.error
import urllib.request

parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--url", default="http://10.10.20.50:8000")
parser.add_argument("--ssh", default="jurre@10.10.20.50", help="Read the key over SSH, not into argv/logs")
parser.add_argument("--key-file", type=Path, help="Use a local mode-0600 key file instead")
parser.add_argument("--timeout", type=int, default=900, help="CPU long-context request timeout")
args = parser.parse_args()
if args.key_file:
    key = args.key_file.read_text().strip()
else:
    key = subprocess.check_output(
        ["ssh", "-o", "BatchMode=yes", args.ssh, "cat ~/.local/state/laya/api-key"],
        text=True,
    ).strip()
if not key:
    raise SystemExit("No API key; refusing unauthenticated testing")


def call(path, body=None, bearer=key):
    headers = {"Content-Type": "application/json"}
    if bearer:
        headers["Authorization"] = f"Bearer {bearer}"
    data = json.dumps(body).encode() if body is not None else None
    request = urllib.request.Request(args.url.rstrip("/") + path, data=data, headers=headers)
    started = time.monotonic()
    try:
        with urllib.request.urlopen(request, timeout=args.timeout) as response:
            return response.status, json.load(response), round(time.monotonic() - started, 3)
    except urllib.error.HTTPError as error:
        return error.code, json.loads(error.read()), round(time.monotonic() - started, 3)


questions = {
    "department": {
        "type": "choice",
        "instructions": "Which department should handle the customer's request?",
        "criteria": {
            "billing": "invoices, payments, duplicate charges and refunds",
            "technical": "software bugs, outages and broken applications",
            "other": "anything unrelated to billing or technical support",
        },
    }
}
short = {
    "state": "We were charged twice for this month's invoice. Please refund the duplicate payment today.",
    "questions": questions,
}
# Above native Router's 8192-token ESTIMATE threshold (characters / 4), but
# below the official HTTP server's 50,000-character state cap. Include many
# numeric tokens so the measured reader token count can also exceed 8192.
long_state = (
    "Customer billing history. Archived entries follow; all old entries are paid.\n"
    + "paid 0123 4567.\n" * 2300
    + "\nCURRENT REQUEST: We were charged twice for this month's invoice. "
      "Please refund the duplicate payment today."
)
assert 32768 < len(long_state) < 50000
long_request = {"state": long_state, "questions": questions}
report = {"endpoint": args.url, "long_state_characters": len(long_state)}
for label, bearer in (("missing_key", None), ("wrong_key", "not-the-key")):
    status, _, _ = call("/v1/systemone", short, bearer=bearer)
    assert status == 401, f"{label}: expected 401, got {status}"
    report[label] = status
status, anonymous, _ = call("/health", bearer=None)
assert status == 200 and anonymous == {"status": "ok"}, anonymous
status, health, _ = call("/health")
assert status == 200 and {"english", "vega"}.issubset(health.get("loaded", [])), health
assert health.get("checkpoint_devices") and all(
    str(device).startswith("cpu") for device in health["checkpoint_devices"].values()
), health
report["health_before"] = health
for label, request, model in (("short", short, "english"), ("long", long_request, "vega")):
    # Deliberately omit model/lang/task: prove the SERVER's native routing.
    route_status, route, _ = call("/v1/route", request)
    assert route_status == 200, route
    status, result, elapsed = call("/v1/systemone", request)
    assert status == 200, result
    assert result.get("routing", {}).get("model") == model, result
    answer = result.get("answers", {}).get("department", {})
    assert answer.get("choice") == "billing", result
    usage = result.get("usage", {})
    assert not usage.get("truncated", False), result
    if label == "long":
        assert usage.get("input_tokens", 0) > 8192, "Test did not actually exceed 8192 reader tokens"
    report[label] = {"seconds": elapsed, "route": route, "result": result}
status, after, _ = call("/health")
assert status == 200 and {"english", "vega"}.issubset(after.get("loaded", [])), after
# A second fast call after long-context inference demonstrates both lanes remain
# usable without an idle unload; restart persistence is a separate operator test.
status, again, elapsed = call("/v1/systemone", short)
assert status == 200 and again["routing"]["model"] == "english", again
report["short_after_long_seconds"] = elapsed
report["health_after"] = after
print(json.dumps(report, indent=2))
