#!/usr/bin/env bash
# Web pages end to end: crawl the sample site into the lake, run what was saved, and check that
# the results point back at the pages. Needs the Scale stack with the lake and sample-site
# profiles and the lake S3 settings from .env.example (as for scripts/batch-smoke.sh).
#
#   scripts/crawl-smoke.sh
#
# 1. `qaechi-batch crawl` with sample-site/crawl.yaml into s3://qaechi-docs/crawl-smoke/<run>/:
#    six pages (one reached only through a script link on the board), the linked CSV and HWPX
#    file and the board's HWPX download without an extension in the manifest, the noindex draft left out, /private/ refused by
#    robots.txt, the external link out of scope.
# 2. Runs the manifest (incremental) and checks that every result in PostgreSQL (qaechi-sink) has
#    the page's sourceUrl, that the CSV was read as a ledger and the HWPX file as a page.
# 3. Crawls again over the same folder: every document is answered 304 and keeps its fingerprint,
#    so an incremental run of the new manifest skips all of them.
# Prints a Markdown summary; CI appends it to the job summary. Each call uses its own folder.
set -euo pipefail
cd "$(dirname "$0")/.."
COMPOSE=(docker compose --env-file versions.env --env-file .env -f stacks/scale/docker-compose.yml)
RUN="crawl-smoke-$(date +%Y%m%d-%H%M%S)"
SITE=http://sample-site:8080
OUT="s3://qaechi-docs/crawl-smoke/$RUN/"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

grep -q '^QAECHI_BATCH_SOURCE_ROOT=s3://qaechi-docs' .env || {
  echo "set the lake S3 settings from .env.example first (QAECHI_BATCH_SOURCE_ROOT=s3://qaechi-docs, ...)" >&2; exit 2; }
[ -n "$("${COMPOSE[@]}" ps -q --status running sample-site)" ] || {
  echo "start the stack with --profile sample-site (and lake)" >&2; exit 2; }

# crawl <manifest>: the spec goes in on stdin, the counts come out as JSON.
crawl() {
  "${COMPOSE[@]}" exec -T batch sh -c \
    'cat > /tmp/crawl.yaml && qaechi-batch crawl --spec /tmp/crawl.yaml --out "$1" --manifest "$2" --json' \
    sh "$OUT" "$1" < sample-site/crawl.yaml
}
# submit <manifest> <run>: an incremental run, waited for; prints the run as JSON.
submit() {
  "${COMPOSE[@]}" exec -T batch sh -c '
    printf "%s" "{\"incremental\":true,\"failThreshold\":0}" > /tmp/spec.json
    qaechi-batch submit "$1" --spec /tmp/spec.json --run-id "$2" --name "crawl smoke" \
      --wait --poll 2 --timeout 600 > /dev/null
    qaechi-batch status "$2" --json' sh "$1" "$2"
}
# manifest <uri>: the manifest rows as a JSON list.
manifest() {
  "${COMPOSE[@]}" exec -T -e URI="$1" batch python - <<'PY'
import json, os
import boto3
bucket, key = os.environ["URI"][5:].split("/", 1)
s3 = boto3.client("s3", endpoint_url=os.environ["QAECHI_S3_ENDPOINT_URL"])
body = s3.get_object(Bucket=bucket, Key=key)["Body"].read().decode()
print(json.dumps([json.loads(line) for line in body.splitlines() if line.strip()]))
PY
}
psql() { "${COMPOSE[@]}" exec -T postgres psql -U qaechi -d qaechi -tA -c "$1"; }

echo "== crawl: $SITE into $OUT"
crawl "s3://qaechi-docs/manifests/$RUN.jsonl" | tee "$TMP/crawl-1.json"
manifest "s3://qaechi-docs/manifests/$RUN.jsonl" > "$TMP/manifest-1.json"
python3 - "$TMP" "$RUN" "$SITE" <<'PY'
import json, sys
tmp, run, site = sys.argv[1:]
c = json.load(open(f"{tmp}/crawl-1.json"))
rows = json.load(open(f"{tmp}/manifest-1.json"))
assert (c["pages"], c["attachments"], c["noindex"], c["notModified"]) == (6, 3, 1, 0), c
assert c["skipped"].get("robots") == 1, c["skipped"]
urls = sorted(r["sourceUrl"] for r in rows)
assert urls == [f"{site}/", f"{site}/board/list.html",
                f"{site}/cmm/fms/FileDown.do?atchFileId=FILE_000000000001&fileSn=0",
                f"{site}/files/ledger.csv", f"{site}/files/payment-request.hwpx",
                f"{site}/notices/2026-12-01.html", f"{site}/notices/2026-12-03.html",
                f"{site}/notices/2026-12-08.html", f"{site}/wiki/onboarding.html"], urls
download = next(r for r in rows if "FileDown.do" in r["sourceUrl"])
assert download["source"].endswith(".hwpx"), download  # the kind came from the file's bytes
for r in rows:
    assert r["sourceKind"] == "sample-site", r
    # Relative to the workers' source root (s3://qaechi-docs).
    assert r["source"].startswith(f"crawl-smoke/{run}/sample-site/"), r
    assert len(r["sha256"]) == 64, r
    want = ("ledger", True) if r["sourceUrl"].endswith(".csv") else ("page", None)
    assert (r["docType"], r.get("lines")) == want, r
print("manifest:", len(rows), "rows, sources under", f"crawl-smoke/{run}/sample-site/")
PY

echo "== run: $RUN"
submit "s3://qaechi-docs/manifests/$RUN.jsonl" "$RUN" > "$TMP/run-1.json"
python3 -c '
import json,sys
r=json.load(open(sys.argv[1])); print("run:", r["status"], r["counts"])
assert r["status"]=="succeeded" and r["counts"]=={"succeeded": 9}, r' "$TMP/run-1.json"

echo "== results: qaechi_extractions carry the page URLs"
"${COMPOSE[@]}" exec -T batch qaechi-batch items "$RUN" --json > "$TMP/items.json"
# The run's job IDs as an SQL list, and the job that read the CSV.
jobs=$(python3 -c 'import json,sys; print(",".join(chr(39) + i["jobId"] + chr(39) for i in json.load(open(sys.argv[1]))))' "$TMP/items.json")
ledger=$(python3 - "$TMP" <<'PY2'
import json, sys
tmp = sys.argv[1]
types = {r["documentId"]: r["docType"] for r in json.load(open(f"{tmp}/manifest-1.json"))}
print(next(i["jobId"] for i in json.load(open(f"{tmp}/items.json")) if types[i["documentId"]] == "ledger"))
PY2
)
for _ in $(seq 1 30); do  # the sink writes shortly after each result
  stored=$(psql "SELECT count(*) FROM qaechi_extractions WHERE job_id IN ($jobs) AND source_url LIKE '$SITE/%'")
  [ "$stored" = 9 ] && break
  sleep 2
done
echo "rows with sourceUrl: $stored (want 9)"; [ "$stored" = 9 ]
psql "SELECT source_url FROM qaechi_extractions WHERE job_id IN ($jobs) ORDER BY source_url"
values=$(psql "SELECT count(*) FROM qaechi_extraction_values WHERE job_id = '$ledger'")
echo "ledger values: $values"; [ "$values" -gt 0 ]

echo "== crawl again over the same folder: 304 for every document"
crawl "s3://qaechi-docs/manifests/$RUN-2.jsonl" | tee "$TMP/crawl-2.json"
manifest "s3://qaechi-docs/manifests/$RUN-2.jsonl" > "$TMP/manifest-2.json"
python3 - "$TMP" <<'PY'
import json, sys
tmp = sys.argv[1]
c = json.load(open(f"{tmp}/crawl-2.json"))
# The six pages, the three files and the noindex draft were stored the first time.
assert (c["pages"], c["attachments"], c["notModified"]) == (6, 3, 10), c
assert (c["new"], c["changed"], c["gone"], c["unchanged"], c["complete"]) == (0, 0, 0, 9, True), c
fp = lambda name: {r["documentId"]: (r["source"], r["sha256"]) for r in json.load(open(f"{tmp}/{name}"))}
assert fp("manifest-1.json") == fp("manifest-2.json"), "fingerprints changed"
print("same sources and fingerprints as the first crawl")
PY

echo "== incremental run of the second manifest: nothing to send"
submit "s3://qaechi-docs/manifests/$RUN-2.jsonl" "$RUN-2" > "$TMP/run-2.json"
python3 -c '
import json,sys
r=json.load(open(sys.argv[1])); print("run:", r["status"], r["counts"])
assert r["status"]=="succeeded" and r["counts"]=={"skipped": 9}, r' "$TMP/run-2.json"

python3 - "$TMP" <<'PY'
import json, sys
tmp = sys.argv[1]
c1, c2 = (json.load(open(f"{tmp}/crawl-{i}.json")) for i in (1, 2))
r1, r2 = (json.load(open(f"{tmp}/run-{i}.json")) for i in (1, 2))
print()
print("### Crawl to results")
print()
print("| Step | Pages | Attachments | Not modified (304) | Left out | Run |")
print("|---|---|---|---|---|---|")
left = lambda c: ", ".join(f"{k} {v}" for k, v in sorted({**c["skipped"], "noindex": c["noindex"]}.items()) if v)
run = lambda r: f"`{r['runId']}` {r['status']}, " + ", ".join(f"{k} {v}" for k, v in sorted(r["counts"].items()))
print(f"| First crawl | {c1['pages']} | {c1['attachments']} | {c1['notModified']} | {left(c1)} | {run(r1)} |")
print(f"| Second crawl | {c2['pages']} | {c2['attachments']} | {c2['notModified']} | {left(c2)} | {run(r2)} |")
PY
