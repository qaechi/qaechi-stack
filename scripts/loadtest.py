#!/usr/bin/env python3
"""Throughput and latency of a running stack, end to end.

    python3 scripts/loadtest.py --jobs 200 --concurrency 20 [--doc ledger.csv --doc-type ledger]

Submits jobs through POST /jobs at a fixed concurrency, waits until each one has finished,
and reports documents per minute and p50/p95/p99 time from submit to finished. Prints Markdown,
so CI can put it in the job summary. Standard library only.

The default document goes through the parser route (no LLM), so the numbers measure the
platform: API, queue, workers and database. LLM-route numbers depend on your model provider.
"""

from __future__ import annotations

import argparse
import json
import os
import statistics
import sys
import threading
import time
import urllib.request
import uuid
from concurrent.futures import ThreadPoolExecutor


def env_token() -> str:
    token = os.getenv("QAECHI_INTERNAL_TOKEN")
    if token:
        return token
    with open(".env", encoding="utf-8") as fh:
        for line in fh:
            if line.startswith("QAECHI_INTERNAL_TOKEN="):
                return line.split("=", 1)[1].strip()
    sys.exit("set QAECHI_INTERNAL_TOKEN or run from the repository root with a .env")


def call(method: str, url: str, token: str, body: dict | None = None) -> dict:
    data = json.dumps(body).encode() if body is not None else None
    req = urllib.request.Request(url, data=data, method=method, headers={
        "X-Internal-Token": token, "Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=30) as resp:
        return json.load(resp)


def one(base: str, token: str, doc: str, doc_type: str, deadline: float) -> tuple[str, float]:
    started = time.monotonic()
    job = call("POST", f"{base}/jobs", token, {
        "documentId": f"load-{uuid.uuid4().hex[:12]}", "source": doc, "docType": doc_type})
    delay = 0.05
    while time.monotonic() < deadline:
        status = call("GET", f"{base}/jobs/{job['jobId']}", token)["status"]
        if status in ("succeeded", "failed"):
            return status, time.monotonic() - started
        time.sleep(delay)
        delay = min(delay * 1.5, 0.5)
    return "timeout", time.monotonic() - started


def pct(values: list[float], p: float) -> float:
    if not values:
        return float("nan")
    values = sorted(values)
    k = max(0, min(len(values) - 1, round(p / 100 * len(values)) - 1))
    return values[k]


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--url", default="http://127.0.0.1:3100")
    ap.add_argument("--jobs", type=int, default=200)
    ap.add_argument("--concurrency", type=int, default=20)
    ap.add_argument("--doc", default="ledger.csv")
    ap.add_argument("--doc-type", default="ledger")
    ap.add_argument("--timeout", type=float, default=600, help="seconds for the whole run")
    ap.add_argument("--label", default=os.getenv("LOADTEST_LABEL", "this host"))
    ap.add_argument("--min-success", type=float, default=0.99,
                    help="exit 1 if fewer jobs than this share succeed")
    args = ap.parse_args()

    token = env_token()
    deadline = time.monotonic() + args.timeout
    results: list[tuple[str, float]] = []
    lock = threading.Lock()

    def task(_: int) -> None:
        try:
            r = one(args.url, token, args.doc, args.doc_type, deadline)
        except Exception as exc:  # noqa: BLE001 - count it as an error and keep going
            r = (f"error: {type(exc).__name__}", 0.0)
        with lock:
            results.append(r)

    t0 = time.monotonic()
    with ThreadPoolExecutor(max_workers=args.concurrency) as pool:
        list(pool.map(task, range(args.jobs)))
    wall = time.monotonic() - t0

    ok = [s for st, s in results if st == "succeeded"]
    by_status: dict[str, int] = {}
    for st, _ in results:
        by_status[st] = by_status.get(st, 0) + 1
    share = len(ok) / max(1, args.jobs)

    print(f"### Load test: {args.jobs} jobs, concurrency {args.concurrency} ({args.label})\n")
    print("| Metric | Value |\n|---|---|")
    print(f"| Succeeded | {len(ok)} of {args.jobs} ({share:.1%}) |")
    print(f"| Throughput | **{len(ok) / wall * 60:,.0f} documents/min** ({len(ok) / wall:.1f}/s) |")
    print(f"| Latency p50, submit to finished | {pct(ok, 50):.2f} s |")
    print(f"| Latency p95 | {pct(ok, 95):.2f} s |")
    print(f"| Latency p99 | {pct(ok, 99):.2f} s |")
    print(f"| Mean | {statistics.fmean(ok) if ok else float('nan'):.2f} s |")
    print(f"| Wall time | {wall:.1f} s |")
    print(f"| Outcomes | {', '.join(f'{k}: {v}' for k, v in sorted(by_status.items()))} |")
    return 0 if share >= args.min_success else 1


if __name__ == "__main__":
    sys.exit(main())
