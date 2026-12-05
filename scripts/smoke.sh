#!/usr/bin/env bash
# End-to-end check of a running stack: parse documents, then confirm that metrics reached
# VictoriaMetrics, traces reached Tempo and Grafana serves the dashboard.
#   scripts/smoke.sh           Lite stack
#   scripts/smoke.sh scale     Scale stack: jobs go through Kafka to the workers, a repeated job
#                              is served from the shared Redis cache, and a qaechi-batch run over
#                              manifests/smoke.jsonl finishes with its report
#                              With the enterprise profile: requests written by qaechi-outbox in a
#                              transaction reach the workers through Debezium, a rolled-back one
#                              never does, a duplicate row gives no second result, a purge sends
#                              nothing, and the worker joins the writer's trace
set -euo pipefail
cd "$(dirname "$0")/.."
STACK=${1:-lite}
COMPOSE=(docker compose --env-file versions.env --env-file .env -f "stacks/$STACK/docker-compose.yml")
TOKEN=$(grep '^QAECHI_INTERNAL_TOKEN=' .env | cut -d= -f2)
GPASS=$(grep '^GRAFANA_ADMIN_PASSWORD=' .env | cut -d= -f2)
P=http://127.0.0.1:3100

api() { curl -fsS "$P$1" -H "X-Internal-Token: $TOKEN"; }
# Parses ledger.csv as document $1, waits until the job succeeds and prints its job ID.
parse() {
  local job status
  job=$(curl -fsS -X POST "$P/jobs" -H "X-Internal-Token: $TOKEN" -H "Content-Type: application/json" \
        -d "{\"documentId\":\"$1\",\"source\":\"ledger.csv\",\"docType\":\"ledger\",\"lines\":true}" \
        | python3 -c 'import sys,json;print(json.load(sys.stdin)["jobId"])')
  for _ in $(seq 1 90); do   # the first queued job also waits for the worker group to join
    status=$(api "/jobs/$job" | python3 -c 'import sys,json;print(json.load(sys.stdin)["status"])')
    [ "$status" = succeeded ] && break
    [ "$status" = failed ] && { echo "job $job failed" >&2; exit 1; }
    sleep 1
  done
  echo "$1: $status" >&2
  [ "$status" = succeeded ]
  echo "$job"
}

echo "== parse 5 documents"
for i in 1 2 3 4 5; do
  parse "smoke-$i" > /dev/null
done

vm() { "${COMPOSE[@]}" exec -T victoriametrics wget -qO- "http://127.0.0.1:8428/api/v1/query?query=$1"; }
echo "== metrics in VictoriaMetrics (waiting for the 10s export)"
for _ in $(seq 1 12); do
  n=$(vm 'sum(qaechi_jobs_total)' | python3 -c 'import sys,json;r=json.load(sys.stdin)["data"]["result"];print(int(float(r[0]["value"][1])) if r else 0)')
  [ "$n" -ge 5 ] && break
  sleep 5
done
echo "qaechi_jobs_total = $n"; [ "$n" -ge 5 ]
for m in qaechi_job_duration_seconds_bucket qaechi_step_duration_seconds_bucket qaechi_values_total qaechi_results_total; do
  c=$(vm "count($m)" | python3 -c 'import sys,json;r=json.load(sys.stdin)["data"]["result"];print(r[0]["value"][1] if r else 0)')
  echo "$m series: $c"; [ "$c" != 0 ]
done

if [ "$STACK" = scale ]; then
  echo "== queue: jobs went through Kafka to the workers"
  for _ in $(seq 1 12); do
    q=$(vm 'sum(qaechi_queue_messages_total{outcome="processed"})' | python3 -c 'import sys,json;r=json.load(sys.stdin)["data"]["result"];print(int(float(r[0]["value"][1])) if r else 0)')
    [ "$q" -ge 5 ] && break
    sleep 5
  done
  echo "worker messages processed = $q"; [ "$q" -ge 5 ]
  rows=$("${COMPOSE[@]}" exec -T postgres psql -U qaechi -d qaechi -tAc \
         "select count(*) from qaechi_jobs where status = 'succeeded' and document_id like 'smoke-%'")
  echo "succeeded jobs in PostgreSQL = $rows"; [ "$rows" -ge 5 ]
  # Informational only. The full output is kept (no head): cutting the pipe short makes the
  # Kafka tool exit 255, which pipefail would turn into a failed smoke test.
  "${COMPOSE[@]}" exec -T kafka /opt/kafka/bin/kafka-consumer-groups.sh \
    --bootstrap-server localhost:9092 --describe --group qaechi-parser-worker || true

  echo "== sink: results landed in the app tables with their evidence"
  for _ in $(seq 1 30); do
    sunk=$("${COMPOSE[@]}" exec -T postgres psql -U qaechi -d qaechi -tAc \
           "select count(*) from qaechi_extractions where status = 'succeeded' and document_id like 'smoke-%'" 2>/dev/null || echo 0)
    [ "${sunk:-0}" -ge 5 ] && break
    sleep 2
  done
  echo "qaechi_extractions rows = $sunk"; [ "$sunk" -ge 5 ]
  vals=$("${COMPOSE[@]}" exec -T postgres psql -U qaechi -d qaechi -tAc \
         "select count(*) from qaechi_extraction_values v join qaechi_extractions e using (job_id) where e.document_id like 'smoke-%'")
  echo "qaechi_extraction_values rows = $vals"; [ "$vals" -ge 5 ]
  for _ in $(seq 1 12); do
    written=$(vm 'sum(qaechi_sink_records_total{outcome="written"})' | python3 -c 'import sys,json;r=json.load(sys.stdin)["data"]["result"];print(int(float(r[0]["value"][1])) if r else 0)')
    [ "$written" -ge 5 ] && break
    sleep 5
  done
  echo "sink records written in VictoriaMetrics = $written"; [ "$written" -ge 5 ]

  echo "== pgvector: the extension is built into the PostgreSQL image and works"
  # In a transaction that is rolled back: the check leaves the database as it was.
  vec=$("${COMPOSE[@]}" exec -T postgres psql -U qaechi -d qaechi -tA -v ON_ERROR_STOP=1 <<'SQL' | tail -n 2 | head -n 1
begin;
create extension if not exists vector;
select extversion || ' ' || round(('[1,0,0]'::vector <=> '[0,1,0]'::vector)::numeric, 3) from pg_extension where extname = 'vector';
rollback;
SQL
)
  echo "pgvector version and cosine distance = $vec"
  [ "$vec" = "$(. ./versions.env; echo "$PGVECTOR_VERSION") 1.000" ]

  if "${COMPOSE[@]}" ps --services --status running | grep -qx sink-parquet; then
    echo "== lake: SeaweedFS buckets and Parquet files from sink-parquet"
    # Counted from inside sink-parquet, which has pyarrow and the S3 credentials.
    lake() {
      "${COMPOSE[@]}" exec -T sink-parquet python - <<'PY'
import os
from pyarrow import fs, parquet
s3 = fs.S3FileSystem(endpoint_override=os.environ["QAECHI_S3_ENDPOINT_URL"], scheme="http")
assert s3.get_file_info("qaechi-docs").type == fs.FileType.Directory, "bucket qaechi-docs missing"
files = [f.path for f in s3.get_file_info(fs.FileSelector("qaechi-lake/sink/extractions", recursive=True))
         if f.path.endswith(".parquet")]
print(sum(parquet.ParquetFile(s3.open_input_file(p)).metadata.num_rows for p in files))
PY
    }
    for _ in $(seq 1 30); do
      rows=$(lake 2>/dev/null || echo 0)
      [ "${rows:-0}" -ge 5 ] && break
      sleep 3
    done
    echo "Parquet rows in s3://qaechi-lake/sink/extractions = $rows"; [ "$rows" -ge 5 ]
  fi

  if "${COMPOSE[@]}" ps --services --status running | grep -qx cdc-relay; then
    echo "== outbox: requests committed with app data reach the workers through Debezium (enterprise)"
    # The writer is qaechi-outbox from PyPI in a throwaway Python container on the stack network,
    # as a service of yours would write: one transaction for its row and the parse request.
    OUTBOX_DOC="outbox-smoke-$(date +%s)"
    TRACE_ID=$(python3 -c 'import secrets;print(secrets.token_hex(16))')
    TP="00-$TRACE_ID-$(python3 -c 'import secrets;print(secrets.token_hex(8))')-01"
    PG_PASS=$(grep '^POSTGRES_PASSWORD=' .env | cut -d= -f2)
    outbox_py() {
      docker run --rm -i --network qaechi-scale_default \
        -e DSN="postgresql://qaechi:$PG_PASS@postgres:5432/qaechi" -e DOC="$OUTBOX_DOC" -e TP="$TP" \
        -e STEP="$1" -e JOB="${2:-}" "$(. ./versions.env; echo "$PYTHON_IMAGE")" sh -c '
          pip install -q --disable-pip-version-check --root-user-action=ignore \
            "qaechi-outbox==$0" "psycopg[binary]>=3.2,<4" >/dev/null && python -' \
        "$(. ./versions.env; echo "$QAECHI_OUTBOX_VERSION")"
    }
    job=$(outbox_py request <<'PY'
import os, psycopg
from qaechi.contracts import JobRequest
from qaechi.outbox import add_parse_request
req = JobRequest(document_id=os.environ["DOC"], source="ledger.csv", doc_type="ledger", lines=True)
with psycopg.connect(os.environ["DSN"]) as conn:
    conn.execute("create table if not exists outbox_smoke_orders (id text primary key, parse_job_id text)")
    job = add_parse_request(conn, req, traceparent=os.environ["TP"])
    conn.execute("insert into outbox_smoke_orders values (%s, %s)", (os.environ["DOC"], job))
# A rolled-back transaction leaves no request behind.
with psycopg.connect(os.environ["DSN"]) as conn:
    add_parse_request(conn, req.model_copy(update={"document_id": os.environ["DOC"] + "-rolled-back"}))
    conn.rollback()
print(job)
PY
)
    echo "outbox job: $job (document $OUTBOX_DOC, trace $TRACE_ID)"
    for _ in $(seq 1 90); do
      st=$(curl -fsS "$P/jobs/$job" -H "X-Internal-Token: $TOKEN" 2>/dev/null \
           | python3 -c 'import sys,json;print(json.load(sys.stdin)["status"])' 2>/dev/null || echo none)
      [ "$st" = succeeded ] && break
      sleep 1
    done
    echo "outbox job status = $st"; [ "$st" = succeeded ]

    echo "== outbox: the same request again (a duplicate row) gives no second result"
    dup_before=$(vm 'sum(qaechi_queue_messages_total{outcome="duplicate"})' | python3 -c 'import sys,json;r=json.load(sys.stdin)["data"]["result"];print(int(float(r[0]["value"][1])) if r else 0)')
    outbox_py duplicate "$job" <<'PY'
import os, psycopg
from qaechi.contracts import JobMessage, JobRequest
from qaechi.outbox import add_job_message
req = JobRequest(document_id=os.environ["DOC"], source="ledger.csv", doc_type="ledger", lines=True)
with psycopg.connect(os.environ["DSN"]) as conn:
    add_job_message(conn, JobMessage(job_id=os.environ["JOB"], request=req), traceparent=os.environ["TP"])
PY
    for _ in $(seq 1 18); do
      dup=$(vm 'sum(qaechi_queue_messages_total{outcome="duplicate"})' | python3 -c 'import sys,json;r=json.load(sys.stdin)["data"]["result"];print(int(float(r[0]["value"][1])) if r else 0)')
      [ "$dup" -gt "$dup_before" ] && break
      sleep 5
    done
    echo "duplicates skipped by the workers = $dup (before: $dup_before)"; [ "$dup" -gt "$dup_before" ]

    echo "== outbox: purge deletes the rows and sends nothing"
    outbox_py purge <<'PY'
import os, psycopg
from datetime import timedelta
from qaechi.outbox import purge
with psycopg.connect(os.environ["DSN"], autocommit=True) as conn:
    n = purge(conn, timedelta(0))
    conn.execute("drop table outbox_smoke_orders")
print("rows purged:", n)
assert n >= 2, n
PY
    sleep 10   # a DELETE the relay did not skip would reach the topic by now
    topic() {
      "${COMPOSE[@]}" exec -T kafka /opt/kafka/bin/kafka-console-consumer.sh --bootstrap-server localhost:9092 \
        --topic "$1" --from-beginning --timeout-ms 15000 --property print.key=true \
        --property print.headers=true 2>/dev/null || true
    }
    topic qaechi.parse.jobs | DOC="$OUTBOX_DOC" JOB="$job" TP="$TP" python3 -c '
import json, os, sys
doc, job, tp = os.environ["DOC"], os.environ["JOB"], os.environ["TP"]
mine = [line.rstrip("\n").split("\t", 2) for line in sys.stdin if doc in line]
print("job messages for", doc, "=", len(mine), "(the request and its duplicate)")
assert len(mine) == 2, mine
for headers, key, value in mine:
    m = json.loads(value)
    assert key == doc, key                                  # plain key, as other producers write it
    assert "traceparent:" + tp in headers and "type:JobMessage" in headers, headers
    assert m["specVersion"] == "1" and m["jobId"] == job and m["request"]["documentId"] == doc, m
print("key, traceparent header and payload as written by qaechi-outbox")'
    results=$(topic qaechi.parse.results | grep -c "\"jobId\": \"$job\"" || true)
    echo "result events for $job = $results"; [ "$results" -eq 1 ]

    echo "== outbox: the worker joined the writer's trace"
    for _ in $(seq 1 12); do
      spans=$(curl -fsS -u "admin:$GPASS" "http://127.0.0.1:3000/api/datasources/proxy/uid/qaechi-traces/api/traces/$TRACE_ID" 2>/dev/null \
              | python3 -c 'import sys,json;d=json.load(sys.stdin);print(sum(len(ss.get("spans",[])) for b in d.get("batches",d.get("resourceSpans",[])) for ss in b.get("scopeSpans",b.get("instrumentationLibrarySpans",[]))))' || echo 0)
      [ "${spans:-0}" -gt 0 ] && break
      sleep 5
    done
    echo "spans in trace $TRACE_ID = $spans"; [ "$spans" -gt 0 ]

    echo "== outbox: replication slot metrics"
    for _ in $(seq 1 12); do
      active=$(vm 'max(qaechi_outbox_slot_active)' | python3 -c 'import sys,json;r=json.load(sys.stdin)["data"]["result"];print(int(float(r[0]["value"][1])) if r else 0)')
      [ "$active" -eq 1 ] && break
      sleep 5
    done
    lag=$(vm 'max(qaechi_outbox_slot_lag_bytes)' | python3 -c 'import sys,json;r=json.load(sys.stdin)["data"]["result"];print(r[0]["value"][1] if r else "none")')
    echo "relay connected = $active, slot lag = $lag bytes"; [ "$active" -eq 1 ] && [ "$lag" != none ]
  fi

  echo "== cache: a repeated job reuses the stored result through Redis"
  api /health | python3 -c 'import sys,json;h=json.load(sys.stdin);print("cache:",h.get("cache"),"| llm_rate_limit:",h.get("llm_rate_limit"));assert h.get("cache")=="redis"'
  job=$(parse smoke-repeat)
  rid=$(api "/jobs/$job" | python3 -c 'import sys,json;print(json.load(sys.stdin)["resultId"])')
  api "/results/$rid" | python3 -c '
import sys,json
r=json.load(sys.stdin)
hit=[n for n in r.get("notes") or [] if n.startswith("cache: reused result")]
print("repeated job:", hit[0] if hit else "no cache note")
assert hit and r["documentId"]=="smoke-repeat"'
  keys=$("${COMPOSE[@]}" exec -T redis redis-cli --scan --pattern 'qaechi:cache:*' | wc -l)
  echo "cache entries in Redis = $keys"; [ "$keys" -ge 1 ]
  for _ in $(seq 1 12); do
    hits=$(vm 'sum(qaechi_cache_lookups_total{outcome="hit"})' | python3 -c 'import sys,json;r=json.load(sys.stdin)["data"]["result"];print(int(float(r[0]["value"][1])) if r else 0)')
    [ "$hits" -ge 1 ] && break
    sleep 5
  done
  echo "cache hits in VictoriaMetrics = $hits"; [ "$hits" -ge 1 ]

  echo "== batch: a run over manifests/smoke.jsonl (5 ledgers, 1 missing file)"
  B=http://127.0.0.1:3200
  bapi() { curl -fsS "$B$1" -H "X-Internal-Token: $TOKEN" "${@:2}"; }
  curl -fsS "$B/health" | python3 -c 'import sys,json;h=json.load(sys.stdin);print("batch health:",h["status"]);assert h["status"]=="ok"'
  # The same runId again returns the existing run, so the smoke test can run twice on one stack.
  bapi /runs -X POST -H "Content-Type: application/json" -d '{"manifest":"/manifests/smoke.jsonl","runId":"smoke-batch",
       "spec":{"defaults":{"docType":"ledger","lines":true},"failThreshold":0.2}}' > /dev/null
  for _ in $(seq 1 90); do
    run=$(bapi /runs/smoke-batch)
    st=$(echo "$run" | python3 -c 'import sys,json;print(json.load(sys.stdin)["status"])')
    case "$st" in succeeded|completed_with_failures|cancelled|failed) break ;; esac
    sleep 2
  done
  echo "$run" | python3 -c '
import sys,json
r=json.load(sys.stdin)
print("run smoke-batch:", r["status"], r["counts"])
assert r["status"]=="succeeded" and r["counts"]=={"succeeded":5,"failed":1}, r'
  bapi "/runs/smoke-batch/items?status=failed" | python3 -c '
import sys,json
i=json.load(sys.stdin)
print("failed:", [(x["documentId"], x["errorCode"]) for x in i])
assert [x["documentId"] for x in i]==["batch-smoke-missing"] and i[0]["errorCode"]=="source_not_found"'
  for _ in $(seq 1 15); do  # the report loop writes finished runs every 15 s
    rep=$(bapi /runs/smoke-batch | python3 -c 'import sys,json;print(json.load(sys.stdin).get("reportUri") or "")')
    [ -n "$rep" ] && break
    sleep 2
  done
  echo "report: $rep"; [ -n "$rep" ]
  "${COMPOSE[@]}" exec -T batch ls /home/qaechi/reports/smoke-batch | sort | tr '\n' ' '; echo
  [ "$("${COMPOSE[@]}" exec -T batch ls /home/qaechi/reports/smoke-batch | wc -l)" -eq 3 ]
  for _ in $(seq 1 12); do
    fin=$(vm 'sum(qaechi_batch_runs_finished_total)' | python3 -c 'import sys,json;r=json.load(sys.stdin)["data"]["result"];print(int(float(r[0]["value"][1])) if r else 0)')
    [ "$fin" -ge 1 ] && break
    sleep 5
  done
  echo "batch runs finished in VictoriaMetrics = $fin"; [ "$fin" -ge 1 ]
fi

echo "== Grafana"
g() { curl -fsS -u "admin:$GPASS" "http://127.0.0.1:3000$1"; }
g /api/dashboards/uid/qaechi-overview | python3 -c 'import sys,json;d=json.load(sys.stdin)["dashboard"];print("dashboard:",d["title"],len(d["panels"]),"panels")'
if [ "$STACK" = scale ]; then
  # Every query of the batch dashboard runs through Grafana's data source: a typo in a metric
  # name or PromQL fails here, and the panels the smoke batch run feeds must have data.
  # Rate panels need two samples older than VictoriaMetrics' 30 s query latency offset, so the
  # data check waits up to a minute after the batch run.
  g /api/dashboards/uid/qaechi-batch | GPASS="$GPASS" python3 -c '
import json, os, sys, time, urllib.parse, urllib.request, base64
d = json.load(sys.stdin)["dashboard"]
auth = "Basic " + base64.b64encode(("admin:" + os.environ["GPASS"]).encode()).decode()
def query(expr):
    expr = expr.replace("$__range", "1h").replace("$__rate_interval", "5m")
    url = ("http://127.0.0.1:3000/api/datasources/proxy/uid/qaechi-metrics/api/v1/query?query="
           + urllib.parse.quote(expr))
    req = urllib.request.Request(url, headers={"Authorization": auth})
    r = json.load(urllib.request.urlopen(req))
    assert r["status"] == "success", (expr, r)
    return r["data"]["result"]
targets = [(p["title"], t["expr"]) for p in d["panels"] for t in p.get("targets", [])]
for _, expr in targets:
    query(expr)
print("dashboard:", d["title"], len(d["panels"]), "panels,", len(targets), "queries OK")
need = {"Runs finished", "Results per minute by outcome", "Documents per minute", "Written"}
for _ in range(15):
    empty = sorted({t for t, e in targets if t in need and not query(e)})
    if not empty:
        break
    time.sleep(5)
print("panels with data:", ", ".join(sorted(need)))
assert not empty, f"no data for: {empty}"'
  if "${COMPOSE[@]}" ps --services --status running | grep -qx cdc-relay; then
    # The outbox dashboard's queries, its relay panels with data, and the provisioned lag alert.
    g /api/dashboards/uid/qaechi-outbox | GPASS="$GPASS" python3 -c '
import json, os, sys, urllib.parse, urllib.request, base64
d = json.load(sys.stdin)["dashboard"]
auth = "Basic " + base64.b64encode(("admin:" + os.environ["GPASS"]).encode()).decode()
def query(expr):
    expr = expr.replace("$__range", "1h").replace("$__rate_interval", "5m")
    url = ("http://127.0.0.1:3000/api/datasources/proxy/uid/qaechi-metrics/api/v1/query?query="
           + urllib.parse.quote(expr))
    r = json.load(urllib.request.urlopen(urllib.request.Request(url, headers={"Authorization": auth})))
    assert r["status"] == "success", (expr, r)
    return r["data"]["result"]
targets = [(p["title"], t["expr"]) for p in d["panels"] for t in p.get("targets", [])]
empty = sorted(t for t, e in targets if t in {"Relay connected", "Slot lag", "Repeats skipped"} and not query(e))
print("dashboard:", d["title"], len(d["panels"]), "panels,", len(targets), "queries OK")
assert not empty, f"no data for: {empty}"'
    g /api/v1/provisioning/alert-rules/qaechi-outbox-slot-lag | python3 -c 'import sys,json;r=json.load(sys.stdin);print("alert rule:",r["title"],"for",r["for"]);assert r["condition"]=="C"'
  fi
fi
for ds in qaechi-metrics qaechi-traces; do
  g "/api/datasources/uid/$ds/health" | python3 -c 'import sys,json;d=json.load(sys.stdin);print("datasource",sys.argv[1],d.get("status"));assert d.get("status")=="OK"' "$ds"
done

echo "== traces in Tempo"
for _ in $(seq 1 12); do
  t=$(g '/api/datasources/proxy/uid/qaechi-traces/api/search?tags=service.name%3Dqaechi-parser&limit=5' \
      | python3 -c 'import sys,json;print(len(json.load(sys.stdin).get("traces") or []))' || echo 0)
  [ "$t" -gt 0 ] && break
  sleep 5
done
echo "traces found: $t"; [ "$t" -gt 0 ]
echo "== smoke OK"
