#!/usr/bin/env bash
# End-to-end batch run over the object store: the Scale stack with the lake profile and the S3
# settings from .env.example ("Read sources, manifests and write reports in the lake").
#
#   scripts/batch-smoke.sh [documents]     default 200
#
# 1. Uploads <documents> distinct ledgers and a manifest to s3://qaechi-docs (SeaweedFS), plus one
#    row whose file does not exist.
# 2. Runs them with `qaechi-batch submit --wait` and checks the counts and the missing file's
#    error code (source_not_found).
# 3. Checks the run's report (JSON, CSV, HTML) in s3://qaechi-lake/reports and the run's Parquet
#    rows from sink-parquet in s3://qaechi-lake/sink.
# Prints a Markdown summary with the throughput; CI appends it to the job summary.
# Every call gets its own run ID and folder, so it can run again on the same stack.
set -euo pipefail
cd "$(dirname "$0")/.."
N=${1:-200}
COMPOSE=(docker compose --env-file versions.env --env-file .env -f stacks/scale/docker-compose.yml)
RUN="batch-smoke-$(date +%Y%m%d-%H%M%S)"
FAIL=0
# Short Python steps run in the containers that already have the clients: boto3 in batch,
# pyarrow in sink-parquet. Both have the S3 endpoint and credentials from .env.
in_batch() { "${COMPOSE[@]}" exec -T -e RUN="$RUN" -e N="$N" batch python - "$@"; }
in_lake() { "${COMPOSE[@]}" exec -T -e RUN="$RUN" sink-parquet python - "$@"; }

grep -q '^QAECHI_SOURCE_S3=s3://qaechi-docs' .env || {
  echo "set the lake S3 settings from .env.example first (QAECHI_SOURCE_S3=s3://qaechi-docs, ...)" >&2; exit 2; }

echo "== upload: $N ledgers and the manifest to s3://qaechi-docs/batch-smoke/$RUN/"
in_batch <<'PY'
import json, os
import boto3
run, n = os.environ["RUN"], int(os.environ["N"])
s3 = boto3.client("s3", endpoint_url=os.environ["QAECHI_S3_ENDPOINT_URL"])
base = open("/data/ledger.csv", encoding="utf-8").read().rstrip("\n")
rows = []
for i in range(1, n + 1):
    key = f"batch-smoke/{run}/ledger-{i:05d}.csv"
    # One extra line per file: every document differs, so the result cache cannot answer for it.
    s3.put_object(Bucket="qaechi-docs", Key=key, Body=f"{base}\nRow {i},1,{i}\n".encode())
    rows.append({"documentId": f"{run}-{i:05d}", "source": key})
rows.append({"documentId": f"{run}-missing", "source": f"batch-smoke/{run}/not-there.csv"})
s3.put_object(Bucket="qaechi-docs", Key=f"manifests/{run}.jsonl",
              Body="".join(json.dumps(r) + "\n" for r in rows).encode())
print(f"uploaded {n} files and manifests/{run}.jsonl ({len(rows)} rows)")
PY

echo "== run: qaechi-batch submit --wait ($RUN)"
"${COMPOSE[@]}" exec -T batch sh -c '
  printf "%s" "{\"defaults\":{\"docType\":\"ledger\",\"lines\":true},\"failThreshold\":0.2}" > /tmp/spec.json
  qaechi-batch submit "s3://qaechi-docs/manifests/$1.jsonl" --spec /tmp/spec.json --run-id "$1" \
    --name "batch smoke" --wait --poll 2 --timeout 1200' sh "$RUN" || FAIL=1
"${COMPOSE[@]}" exec -T batch qaechi-batch status "$RUN" --json > /tmp/batch-run.json
python3 - "$N" <<'PY'
import json, sys
n = int(sys.argv[1])
r = json.load(open("/tmp/batch-run.json"))
print("run:", r["status"], r["counts"])
assert r["status"] == "succeeded", r["status"]
assert r["counts"] == {"succeeded": n, "failed": 1}, r["counts"]
PY
[ "$FAIL" = 0 ]
"${COMPOSE[@]}" exec -T batch qaechi-batch items "$RUN" --status failed --json | python3 -c '
import sys,json
i=json.load(sys.stdin)
print("failed:", [(x["documentId"], x["errorCode"]) for x in i])
assert len(i)==1 and i[0]["documentId"].endswith("-missing") and i[0]["errorCode"]=="source_not_found", i'

echo "== report: s3://qaechi-lake/reports/$RUN/"
for _ in $(seq 1 20); do  # the report loop writes finished runs every 15 s
  rep=$("${COMPOSE[@]}" exec -T batch qaechi-batch status "$RUN" --json \
        | python3 -c 'import sys,json;print(json.load(sys.stdin).get("reportUri") or "")')
  [ -n "$rep" ] && break
  sleep 2
done
echo "reportUri: $rep"; [ "${rep#s3://qaechi-lake/reports/}" != "$rep" ]
in_batch <<'PY'
import os
import boto3
s3 = boto3.client("s3", endpoint_url=os.environ["QAECHI_S3_ENDPOINT_URL"])
keys = sorted(o["Key"] for o in s3.list_objects_v2(Bucket="qaechi-lake",
              Prefix=f"reports/{os.environ['RUN']}/").get("Contents", []))
print("report files:", " ".join(k.rsplit("/", 1)[1] for k in keys))
assert len(keys) == 3 and {k.rsplit(".", 1)[1] for k in keys} == {"json", "csv", "html"}, keys
PY

echo "== lake: Parquet rows for the run in s3://qaechi-lake/sink"
lake_rows() {
  in_lake <<'PY'
import os
from pyarrow import fs, parquet
s3 = fs.S3FileSystem(endpoint_override=os.environ["QAECHI_S3_ENDPOINT_URL"], scheme="http")
sel = fs.FileSelector(f"qaechi-lake/sink/extractions/run_id={os.environ['RUN']}", recursive=True,
                      allow_not_found=True)
files = [f.path for f in s3.get_file_info(sel) if f.path.endswith(".parquet")]
print(sum(parquet.ParquetFile(s3.open_input_file(p)).metadata.num_rows for p in files))
PY
}
want=$((N + 1))  # failed jobs are recorded too (QAECHI_SINK_INCLUDE_FAILED, default true)
for _ in $(seq 1 40); do
  rows=$(lake_rows 2>/dev/null || echo 0)
  [ "${rows:-0}" -ge "$want" ] && break
  sleep 3
done
echo "Parquet rows for $RUN = $rows (want $want)"; [ "$rows" -ge "$want" ]

python3 - "$N" <<'PY'
import json, sys
from datetime import datetime
n = int(sys.argv[1])
r = json.load(open("/tmp/batch-run.json"))
t = lambda k: datetime.fromisoformat(r[k].replace("Z", "+00:00"))
secs = max((t("finishedAt") - t("startedAt")).total_seconds(), 1)
done = sum(r["counts"].values())
print()
print("### Batch run over S3")
print()
print("| Run | Documents | Succeeded | Failed | Wall time | Documents per minute |")
print("|---|---|---|---|---|---|")
print(f"| `{r['runId']}` | {done} | {r['counts'].get('succeeded', 0)} | {r['counts'].get('failed', 0)} "
      f"| {secs:.0f} s | {done / secs * 60:.0f} |")
PY
