#!/usr/bin/env bash
# End-to-end check of a running Lite stack: parse documents, then confirm that metrics reached
# VictoriaMetrics, traces reached Tempo and Grafana serves the dashboard.
set -euo pipefail
cd "$(dirname "$0")/.."
COMPOSE=(docker compose --env-file versions.env --env-file .env -f stacks/lite/docker-compose.yml)
TOKEN=$(grep '^QAECHI_INTERNAL_TOKEN=' .env | cut -d= -f2)
GPASS=$(grep '^GRAFANA_ADMIN_PASSWORD=' .env | cut -d= -f2)
P=http://127.0.0.1:3100

echo "== parse 5 documents"
for i in 1 2 3 4 5; do
  job=$(curl -fsS -X POST "$P/jobs" -H "X-Internal-Token: $TOKEN" -H "Content-Type: application/json" \
        -d "{\"documentId\":\"smoke-$i\",\"source\":\"ledger.csv\",\"docType\":\"ledger\",\"lines\":true}" \
        | python3 -c 'import sys,json;print(json.load(sys.stdin)["jobId"])')
  for _ in $(seq 1 30); do
    status=$(curl -fsS "$P/jobs/$job" -H "X-Internal-Token: $TOKEN" | python3 -c 'import sys,json;print(json.load(sys.stdin)["status"])')
    [ "$status" = succeeded ] && break
    [ "$status" = failed ] && { echo "job $job failed"; exit 1; }
    sleep 1
  done
  echo "job $i: $status"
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

echo "== Grafana"
g() { curl -fsS -u "admin:$GPASS" "http://127.0.0.1:3000$1"; }
g /api/dashboards/uid/qaechi-overview | python3 -c 'import sys,json;d=json.load(sys.stdin)["dashboard"];print("dashboard:",d["title"],len(d["panels"]),"panels")'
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
