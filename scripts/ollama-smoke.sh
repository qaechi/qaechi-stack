#!/usr/bin/env bash
# Checks a running Lite stack started with the ollama profile: the model answers, a document
# without a parser is read by it, and token and time metrics reach VictoriaMetrics.
# Run by hand or by the manual "Ollama smoke" workflow; CI does not download models on every change.
#   COMPOSE_PROFILES=ollama QAECHI_LLM_PROVIDER=ollama QAECHI_LLM_MODEL=gemma4:e2b in .env, then
#   scripts/ollama-smoke.sh
set -euo pipefail
cd "$(dirname "$0")/.."
COMPOSE=(docker compose --env-file versions.env --env-file .env -f stacks/lite/docker-compose.yml)
TOKEN=$(grep '^QAECHI_INTERNAL_TOKEN=' .env | cut -d= -f2)
P=http://127.0.0.1:3100
api() { curl -fsS "$P$1" -H "X-Internal-Token: $TOKEN"; }

echo "== health and doctor"
api /health | python3 -c '
import sys,json
h=json.load(sys.stdin)
print("llm:", h["llm"], "| provider:", h.get("llm_provider"), "| model:", h.get("llm_model"))
assert h["llm"] is True and h.get("llm_provider") == "ollama", h'
"${COMPOSE[@]}" exec -T parser qaechi-parser doctor

echo "== a document without a parser goes to the model"
# docType "summary" has no parser, so the model picks the values and quotes them.
job=$(curl -fsS -X POST "$P/jobs" -H "X-Internal-Token: $TOKEN" -H "Content-Type: application/json" \
      -d '{"documentId":"ollama-smoke","source":"ledger.csv","docType":"summary",
           "fields":[{"name":"total","kind":"number","description":"the total amount"}]}' \
      | python3 -c 'import sys,json;print(json.load(sys.stdin)["jobId"])')
started=$(date +%s)
for _ in $(seq 1 120); do   # a small model on a CPU runner takes tens of seconds per call
  status=$(api "/jobs/$job" | python3 -c 'import sys,json;print(json.load(sys.stdin)["status"])')
  [ "$status" = succeeded ] || [ "$status" = failed ] && break
  sleep 5
done
echo "job $job: $status in $(( $(date +%s) - started ))s"
[ "$status" = succeeded ] || { api "/jobs/$job"; exit 1; }
rid=$(api "/jobs/$job" | python3 -c 'import sys,json;print(json.load(sys.stdin)["resultId"])')
api "/results/$rid" | python3 -c '
import sys,json
r=json.load(sys.stdin)
total=(r["fields"].get("total") or {})
print("route:", r["route"], "| stub:", r.get("stub"), "| total:", total.get("value"),
      "| groundedness:", r.get("groundedness"))
assert r["route"] == "llm" and not r.get("stub"), r'
# The value is not checked: a 2B model may answer null, which is the right answer without evidence.

vm() { "${COMPOSE[@]}" exec -T victoriametrics wget -qO- "http://127.0.0.1:8428/api/v1/query?query=$1"; }
echo "== token and time metrics (waiting for the 10s export)"
for _ in $(seq 1 12); do
  n=$(vm 'sum(qaechi_llm_tokens_total{provider="ollama"})' | python3 -c 'import sys,json;r=json.load(sys.stdin)["data"]["result"];print(int(float(r[0]["value"][1])) if r else 0)')
  [ "$n" -gt 0 ] && break
  sleep 5
done
echo "qaechi_llm_tokens_total{provider=\"ollama\"} = $n"; [ "$n" -gt 0 ]
c=$(vm 'count(qaechi_llm_call_duration_seconds_bucket{provider="ollama"})' | python3 -c 'import sys,json;r=json.load(sys.stdin)["data"]["result"];print(r[0]["value"][1] if r else 0)')
echo "qaechi_llm_call_duration_seconds series: $c"; [ "$c" != 0 ]
echo "ollama smoke: ok"
