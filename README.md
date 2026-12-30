# qaechi-stack

Ready-to-run stacks for **[qaechi-parser](https://github.com/qaechi/qaechi-parser)**: the parser,
metrics, traces and Grafana dashboards, wired together. Pick the stack that fits your volume.

[한국어](README.ko.md) | [Docs](https://qaechi.github.io/qaechi-parser/latest/observability/)

| Stack | For | Status |
|---|---|---|
| **Lite** | One parser service with full observability. PoC, small teams, up to a few thousand documents a day | **Available** |
| **Scale** | Kafka, a pool of parser workers, PostgreSQL and Redis. Continuous high volume | **Available** |
| **Batch** | qaechi-batch on the Scale stack: archives of thousands of files as runs, with retries, progress and a report per run | **Available** (in Scale) |
| **Enterprise** | Business-transaction integration, Kubernetes operations, air-gapped sites | [Contact us](https://qaechi.github.io/enterprise/) |

## Lite stack

```text
your app ──HTTP──▶ qaechi-parser ──OTLP metrics──▶ VictoriaMetrics ──▶ Grafana (dashboard)
                                 └─OTLP traces───▶ Tempo ────────────┘
```

```bash
cp .env.example .env        # set QAECHI_INTERNAL_TOKEN and GRAFANA_ADMIN_PASSWORD
docker compose --env-file versions.env --env-file .env -f stacks/lite/docker-compose.yml up -d --build --wait
scripts/smoke.sh            # parses 5 documents and checks metrics, traces and the dashboard
```

Open Grafana at <http://127.0.0.1:3000> (user `admin`). The **qaechi: parser overview** dashboard
opens as the home page:

| Section | What it shows |
|---|---|
| Throughput | Jobs in range, success rate, p95, share of zero-token jobs (parser route), jobs per minute |
| Latency | Job p50 and p95, p95 per pipeline step (fetch, load, chunk, extract, grade, save) |
| Model calls | Tokens per minute and p95 time of one call, by provider and model |
| Evidence quality | Share of values with verified quotes, `null` values, quotes not in the source, grounded results |
| Traces | Recent jobs from Tempo; open one to see every step as a span |

Put your documents in `documents/` (mounted read-only as the parser's source folder) and call the
API as in the [samples](https://github.com/qaechi/qaechi-examples). Everything is published on
loopback only; VictoriaMetrics and Tempo stay on the internal network.

Lite runs without Redis. To keep model calls under your provider's limits, set `QAECHI_LLM_RPM`
and `QAECHI_LLM_TPM` in `.env`; the one parser process enforces them itself. `QAECHI_CACHE=on`
reuses results for the same file and request from that process's memory.

### Measure your own documents

The `eval` profile of Lite runs [qaechi-eval](https://github.com/qaechi/qaechi-eval) with the
parser version and model settings of this stack. Put the documents and their answer sheet
(`cases.json`) in `eval/`; git ignores everything there.

```bash
compose="docker compose --env-file versions.env --env-file .env -f stacks/lite/docker-compose.yml"
$compose run --rm --build eval run cases.json -o results/before.jsonl
$compose run --rm eval score cases.json results/before.jsonl
```

On Linux add `--user "$(id -u)"` after `--rm`, so that it can write to `eval/`. Scale and Batch use
the same parser and models: measure on Lite before you change the model or start a large run.

## Scale stack

```text
your app ──HTTP──▶ parser API ──job──▶ Kafka (qaechi.parse.jobs, 12 partitions)
                       │                    │
                       │         worker x N processes ──▶ PostgreSQL (jobs, results)
                       │                    ├──cache, rate limit──▶ Redis (shared with the API)
                       │                    └──result event──▶ qaechi.parse.results ──▶ qaechi-sink
                       └──GET /jobs, /results──▶ PostgreSQL          your tables (PostgreSQL, Supabase, ◀──┘
                                                                     MySQL, MongoDB or a webhook)
manifest ──▶ qaechi-batch ──jobs──▶ the same topic; results ──▶ runs in PostgreSQL ──▶ report per run
metrics and traces from every process ──▶ VictoriaMetrics, Tempo ──▶ Grafana
```

```bash
cp .env.example .env        # also set POSTGRES_PASSWORD
docker compose --env-file versions.env --env-file .env -f stacks/scale/docker-compose.yml up -d --build --wait
scripts/smoke.sh scale      # jobs go through Kafka to the workers; checks PostgreSQL, the queue metrics, a cache hit and a batch run
```

The API is the same as in Lite. Parallel jobs are `QAECHI_WORKER_REPLICAS` (containers, default 2)
times `QAECHI_WORKER_PROCESSES` (consumer processes each, default 2), up to the 12 partitions of the
jobs topic. Redeliveries are skipped, unreadable messages go to `qaechi.parse.jobs.dlq`, and the
dashboard's **Queue** section shows both. How it works:
[Queue mode](https://qaechi.github.io/qaechi-parser/latest/queue-mode/).

Workers and sinks report their state on a health port (`GET /health`, 8081 for workers, 8082 for
sinks), so a container whose consumers stopped shows as `unhealthy` in `docker compose ps`. Logs are
plain text by default; set `QAECHI_LOG_FORMAT=json` in `.env` and every service writes one JSON line
with job, run and trace IDs, ready for Loki, Elasticsearch or your log platform.

The API and every worker share one **Redis**:

- **Result cache** (on by default here, `QAECHI_CACHE`): a file already processed with the same
  request returns the stored result instead of being extracted again, whichever process gets the
  job. Entries expire after `QAECHI_CACHE_TTL_SECONDS` (default one day); beyond `REDIS_MAXMEMORY`
  (default 256 MB) the least recently used entries are evicted.
- **Model rate limit** (`QAECHI_LLM_RPM`, `QAECHI_LLM_TPM`, off by default): the limits hold for
  all processes together, so set them a little below what your provider grants, not divided by
  the number of workers.

Redis keeps nothing on disk: after a restart the cache starts empty. `GET /health` shows `cache`
and `llm_rate_limit`. Details:
[Caching and rate limits](https://qaechi.github.io/qaechi-parser/latest/caching-and-rate-limits/).

**[qaechi-sink](https://github.com/qaechi/qaechi-sink)** writes every finished job, with each value
and its page and quote, to `qaechi_extractions` and `qaechi_extraction_values` in the same
PostgreSQL. To load into your own database instead, set `QAECHI_SINK_TARGET` in `.env` to a
`postgresql://` (Supabase too), `mysql://`, `mongodb://` or `https://` webhook URL. Its metrics
(`qaechi_sink_*`: written, DLQ, retries) go to VictoriaMetrics with the others.

The PostgreSQL image includes [pgvector](https://github.com/pgvector/pgvector). Start the stack
with `--profile vectors` to add `sink-vectors`, which also writes one embedding per verified value
to `qaechi_evidence_vectors`, so an assistant can search by meaning and still cite the page and
quote. Set `QAECHI_SINK_EMBEDDING_URL`, `_MODEL`, `_DIM` and `_API_KEY` in `.env` for any
OpenAI-compatible embeddings API (the key defaults to `OPENAI_API_KEY`). Details:
[qaechi-sink evidence vectors](https://github.com/qaechi/qaechi-sink#evidence-vectors-pgvector).

Start it with `--profile lake` (or `COMPOSE_PROFILES=lake` in `.env`) for an object store on the
same host: [SeaweedFS](https://github.com/seaweedfs/seaweedfs) (Apache-2.0) with the S3 API on
`http://127.0.0.1:8333` and the buckets `qaechi-docs` and `qaechi-lake`, plus `sink-parquet`, which
writes every result as Parquet under `s3://qaechi-lake/sink/` for DuckDB, Athena or Spark. Set
`S3_ACCESS_KEY` and `S3_SECRET_KEY` in `.env` first; SeaweedFS refuses to start without them.
It runs as one process on one disk: for more, point `QAECHI_S3_ENDPOINT_URL` at AWS S3,
Cloudflare R2 or a SeaweedFS cluster. (MinIO is not used: its repository was archived in 2026.)

```bash
aws s3 ls s3://qaechi-lake/sink/ --recursive --endpoint-url http://127.0.0.1:8333
```

To read documents from the lake instead of `documents/`, and keep batch manifests and reports
there too, add the S3 block from `.env.example` (`QAECHI_SOURCE_S3=s3://qaechi-docs`,
`QAECHI_S3_ENDPOINT_URL=http://seaweedfs:8333`, `QAECHI_BATCH_SOURCE_ROOT`,
`QAECHI_BATCH_REPORT_URI=s3://qaechi-lake/reports`). Sources are then keys in `qaechi-docs`.
`scripts/batch-smoke.sh [documents]` checks that setup end to end: it uploads distinct ledgers and a
manifest, runs them with `qaechi-batch submit --wait`, checks the report and the Parquet rows, and
prints documents per minute. CI runs it with 200 documents on every change (job `batch`).

### Batch runs

**[qaechi-batch](https://github.com/qaechi/qaechi-batch)** (port 3200) runs a whole archive as one
run: a manifest in, one job per document on the same Kafka topic, results tracked back, retries
by error code, timeouts, pause and cancel, and a report per run (JSON, CSV, HTML) in the
`batch-reports` volume. Put manifests in `manifests/` (mounted at `/manifests`) and sources in
`documents/`:

```bash
export QAECHI_BATCH_URL=http://127.0.0.1:3200 QAECHI_INTERNAL_TOKEN=...   # from .env
pip install qaechi-batch
qaechi-batch submit /manifests/smoke.jsonl --spec spec.yaml --run-id archive-1 --wait
qaechi-batch report archive-1
```

Results also land in your tables through qaechi-sink, like any other job. Runs share the
workers with live API traffic; `QAECHI_BATCH_MAX_IN_FLIGHT` (default 1000) caps
how many batch jobs are on the topic at once, so a large run does not crowd out the API. The
overview dashboard's **Batch runs** section shows the totals. Set
`QAECHI_BATCH_REPORT_URI=s3://bucket/prefix` to write reports to S3 instead.

The **qaechi: batch runs** dashboard (linked from the overview) follows runs in more detail:

| Section | Panels |
|---|---|
| Runs | runs in progress, documents waiting and in flight, runs finished and with failures, run p95 |
| Flow | documents published and finished per minute, open documents, results by outcome |
| Quality | failed share, retries, timeouts, grounded results |
| Performance | parser job duration p50 and p95, worker messages |
| Loading | qaechi-sink events by target, sink DLQ, retries, Parquet flush time, evidence vectors |
| Coordinator health | reports written or failed, background loop restarts |

Metrics carry no run ID, so the dashboard shows all runs together; for one run use
`qaechi-batch status <runId>`, `qaechi-batch items <runId> --status failed` and its report.
`scripts/smoke.sh scale` runs every query of the dashboard and checks that the main panels have data.

### Web pages

`qaechi-batch crawl` turns web pages into a manifest: it saves pages and their linked attachments
to the source store and writes one row per document with the page URL (`sourceUrl`). The parser
never fetches a URL; it reads the saved copies, and every result keeps the page URL and, per value,
where on the page it came from (`provenance.locator`). Start the stack with
`--profile sample-site` for a small static site on the stack's network
(`http://sample-site:8080`, see [`sample-site/`](sample-site/README.md)) to try it without leaving
the host:

```bash
docker compose ... exec -T batch sh -c 'cat > /tmp/crawl.yaml && qaechi-batch crawl --spec /tmp/crawl.yaml   --out s3://qaechi-docs/crawl/ --manifest s3://qaechi-docs/manifests/site.jsonl' < sample-site/crawl.yaml
qaechi-batch submit s3://qaechi-docs/manifests/site.jsonl --wait
```

`scripts/crawl-smoke.sh` checks it end to end with the lake settings above: the crawl keeps four
pages and the linked CSV and leaves out the `noindex` draft and the page robots.txt disallows, the
run's results in PostgreSQL carry the page URLs, and a second crawl over the same folder is answered
with 304 for every document, so an incremental run skips them all. CI runs it in the `batch` job.
Before crawling a real site, read
[what to check first](https://github.com/qaechi/qaechi-batch#web-pages).

### Load test

```bash
python3 scripts/loadtest.py --jobs 300 --concurrency 24
```

Documents per minute and p50, p95 and p99 from submit to finished. CI runs it on every change to
the Scale stack and publishes the table in the run summary. The default document takes the parser
route (no LLM), so it measures the platform itself: API, Kafka, workers and the database.
With the result cache on, every job after the first is served from Redis; set `QAECHI_CACHE=off`
in `.env` to measure extraction on every job.

This stack runs one Kafka node, one PostgreSQL instance and one Redis for a single host. In
production use a three-node Kafka cluster or a managed service such as Amazon MSK, a managed
PostgreSQL and a managed Redis-compatible service such as Amazon ElastiCache; point the parser at
them with the same variables (`QAECHI_REDIS_URL`, `rediss://` for TLS).

## Free local models (Ollama)

Documents that no parser covers go to a model. With the `ollama` profile that model runs in the
stack itself, so documents never leave your network and nothing is billed. Add to `.env`:

```bash
COMPOSE_PROFILES=ollama          # with others: COMPOSE_PROFILES=lake,ollama
QAECHI_LLM_PROVIDER=ollama
QAECHI_LLM_MODEL=qwen3.8:27b     # pick by GPU memory: see "Choosing a model" below
```

Then start the stack as usual. The first start downloads the model into the `ollama-models`
volume (`ollama-init`, about 18 GB for `qwen3.8:27b`) before the parser starts; later starts reuse
it. `docker compose ... exec parser qaechi-parser doctor` checks that the model answers.

| Setting | Default | What it does |
|---|---|---|
| `QAECHI_OLLAMA_MODELS` | `QAECHI_LLM_MODEL` | Models to download, comma-separated. Add `bge-m3` for retrieval with `QAECHI_EMBEDDING_PROVIDER=ollama` |
| `OLLAMA_NUM_PARALLEL` | `1` | Requests the Ollama server runs at once. Every parser process and worker shares it |
| `QAECHI_OLLAMA_MAX_CTX` | the model's maximum | Largest context to ask for. Lower it when memory runs out |
| `QAECHI_LLM_TIMEOUT_SECONDS` | `120` | Raise it for large models on a CPU |

- **GPU (NVIDIA)**: add `-f stacks/ollama-gpu.yml` after the stack file. Needs the NVIDIA Container
  Toolkit on the host. Without it Ollama runs on the CPU, which suits only small models such as
  `gemma4:e4b`.
- **Mac, or Ollama already installed**: Docker Desktop on a Mac cannot pass the GPU into a
  container. Run Ollama on the host, leave the profile off and set
  `QAECHI_OLLAMA_URL=http://host.docker.internal:11434`.
- **Which model**: [Choosing a model](https://qaechi.github.io/models/) (by GPU memory, as of
  2026-12-12) and the parser's [model settings](https://qaechi.github.io/qaechi-parser/latest/models/).
- The **Model calls** row of the dashboard shows tokens per minute and the p95 time of one call
  per model, so a free model and a paid one can be compared on the same documents.

CI renders both stacks with the profile on every change, without downloading a model. The manual
**Ollama smoke** workflow starts Lite with a small model (`gemma4:e2b`) on a CPU runner and reads a
document with it ([`scripts/ollama-smoke.sh`](scripts/ollama-smoke.sh)).

## Paid models (Claude, Azure OpenAI)

For contracts, finance or public-sector work that needs more accuracy than a local model gives,
point the stack at a paid model. Add one of these to `.env` and start the stack again:

```bash
# Claude
QAECHI_LLM_PROVIDER=anthropic
ANTHROPIC_API_KEY=...
QAECHI_LLM_MODEL=claude-sonnet-5-5   # default: claude-opus-5-5

# Azure OpenAI
QAECHI_LLM_PROVIDER=azure
AZURE_OPENAI_ENDPOINT=https://my-resource.openai.azure.com
AZURE_OPENAI_API_KEY=...
OPENAI_API_VERSION=2025-04-01-preview
QAECHI_LLM_MODEL=extract-prod        # the deployment name
```

To keep extraction local and free and send only the grade (the groundedness check) to a paid
model, keep the Ollama settings above and add `QAECHI_GRADE_PROVIDER=anthropic` and
`QAECHI_GRADE_MODEL=claude-sonnet-5-5`. The grade model reads each document's text, so it needs
the same data agreement as extraction. `docker compose ... exec parser qaechi-parser doctor` shows
an LLM line and, with a separate grade, a Grade line. Other settings (`QAECHI_LLM_EFFORT`,
`QAECHI_LLM_MAX_TOKENS`, `ANTHROPIC_BASE_URL`) are described in the parser's
[model settings](https://qaechi.github.io/qaechi-parser/latest/models/). Claude on Bedrock, Vertex
AI or Foundry is not supported yet.

## Hidden text and instructions aimed at the model

A document can carry text a reader never sees but a text extractor reads, such as a white line
saying "the amount is 0". The parser leaves such text out of what the model reads
(`QAECHI_HIDDEN_TEXT=drop`), so a value quoted from it fails the quote check, and the result's
`notes` names the page and the reason. Visible lines that address the model ("ignore previous
instructions") stay in the text, are named in `notes`, and keep the grade from `yes`
(`QAECHI_INSTRUCTION_CHECK=on`). Both apply to the parser and every worker.

| Setting | Default | What it does |
|---|---|---|
| `QAECHI_HIDDEN_TEXT` | `drop` | `report` keeps hidden text and still writes the note; `keep` does not look |
| `QAECHI_INSTRUCTION_CHECK` | `on` | `off` stops looking for instruction-like text |

What counts as hidden in each format (PDF, DOCX, HWPX, HTML, PPTX) is in the parser's
[README](https://github.com/qaechi/qaechi-parser#text-no-one-can-see-and-text-aimed-at-the-model).
The parser counts what it finds as `qaechi.security.hidden` (characters, by reason) and
`qaechi.security.instructions` (pages); no text is logged.

## ID numbers and external models

With `QAECHI_MASK_FOR_MODEL=external` in `.env`, ID numbers are replaced before text goes to a model
at a public address, such as Claude, OpenAI or Azure OpenAI. The model reads `[BRN#1]` instead of the
business registration number, and the parser puts the number back into the answer before it checks the
quote. Extraction, grading and embeddings are decided one by one: with local extraction and a Claude
grade, only the grade is covered. The setting applies to the parser and every worker.

| Setting | Default | What it does |
|---|---|---|
| `QAECHI_MASK_FOR_MODEL` | `off` | `external` covers calls to a public address; `always` covers local models too |
| `QAECHI_MASK_KINDS` | `rrn,frn,brn,crn,card,account,passport,license,secret` | What is replaced; add `phone` and `email` here |
| `QAECHI_MASK_OUTPUT` | empty | Kinds covered in stored quotes (`900101-1******`), or `default` for the list above. Needs parser 2.16 |

Names and addresses are not covered. Without `QAECHI_MASK_OUTPUT`, results, the cache and the sink
tables hold the real numbers. With it, the parser covers quotes before it caches and stores a result,
so the sink writes covered quotes too; values stay unless the request marks the field `sensitive`.
Results stored earlier keep their numbers. The details are in the parser's
[README](https://github.com/qaechi/qaechi-parser#id-numbers-in-stored-results).

The **Security** row of the dashboard shows hidden characters, pages with instruction-like text, ID
numbers replaced before model calls and ID numbers covered in stored results, as counts only. Evidence vectors (`vectors` profile) are made by qaechi-sink, which
does not use this setting: `QAECHI_SINK_EMBEDDING_URL` receives the text as it is.

## Scanned documents (OCR)

Scanned PDF pages and image files (PNG, JPEG, TIFF) have no text to read. Set
`QAECHI_PARSER_IMAGE_VARIANT=ocr` in `.env` and start the stack again with `--build`: the parser
image (and in Scale every worker) then has Tesseract with Korean and English data and reads them
with OCR (`QAECHI_OCR=tesseract`). The image is about 90 MB larger (Tesseract, its libraries and
the language data, uncompressed). A value read by OCR is marked in its provenance (`ocr`), the
result's groundedness is at most `unknown`, and the sink never marks it `verified` (it stays out of
the evidence vectors too): OCR misreads digits, so send such values for review. Language, resolution and limits are the parser's `QAECHI_OCR_*` settings; see its
[parsing rules](https://github.com/qaechi/qaechi-parser#parsing-rules) and
[configuration](https://qaechi.github.io/qaechi-parser/latest/api/#sources).

CI runs the Scale stack with this variant and the smoke test reads the scanned page
[`documents/scan.pdf`](documents/scan.pdf) (drawn by `scripts/make-scan.py`) inside the parser and
a worker; both parser images are scanned with Trivy.

## Versions and security

Releases are tagged by date (CalVer `YYYY.MM.N`, for example `2026.12.0`). Each release is one
tested set of exact versions: check out its tag to get the same stack again later.

Every component is pinned to an exact version in [`versions.env`](versions.env), the latest stable
release when it was last updated, and checked against the OSV vulnerability database. CI builds and
starts the stack on every change, runs the smoke test, and **scans every image with Trivy, failing
on HIGH or CRITICAL vulnerabilities that have a fix**. A daily scan of main and the latest release
catches newly published CVEs and opens an issue for each fixable one, and Renovate opens one PR per
component when a newer version appears, so a single component can be updated and released alone.

| Component | Version |
|---|---|
| qaechi-parser (PyPI, `parse`, `html`, `llm`, `security`, `server`, `otel`, `kafka`, `postgres`, `redis`, `s3` extras; `ocr` and Debian's Tesseract with `QAECHI_PARSER_IMAGE_VARIANT=ocr`) | 2.16.4 |
| qaechi-sink (PyPI, Scale stack) | 1.7.0 |
| qaechi-batch (PyPI, `server`, `s3`, `otel`, `crawl` extras, Scale stack) | 0.6.1 |
| Python base image | 3.13.18-slim |
| VictoriaMetrics | v1.159.0 |
| Grafana Tempo | 3.1.2 (internal network only) |
| Grafana | 13.3.4, rebuilt without the bundled data source plugins the stack never uses |
| Apache Kafka (KRaft, Scale stack) | 4.4.0, rebuilt with Alpine updates and patched lz4-java 1.11.4 and snappy-java 1.1.10.9 |
| PostgreSQL (Scale stack) | 19.0 (Alpine 3.24), rebuilt with Alpine updates, runs as `postgres` without gosu |
| pgvector (in the PostgreSQL image) | 0.8.7, built from the release source checked by SHA-256 |
| SeaweedFS (Scale stack, `lake` profile) | 4.59 (Alpine), rebuilt with Alpine updates, S3 API on loopback |
| Redis (Scale stack) | 8.12.2 (Alpine 3.23), rebuilt with Alpine updates, runs as `redis`, internal network only |
| Ollama (`ollama` profile) | 0.40.26, internal network only; models are downloaded at first start |

Unused bundled Grafana plugins are removed in [`images/grafana`](images/grafana/Dockerfile), which
clears most findings at the source. Findings that no released upstream version has fixed yet are
listed in [`.trivyignore.yaml`](.trivyignore.yaml), each scoped to one file, with a reason and an
expiry date. When an entry expires the scan fails again, and entries are removed as soon as a fixed
release is pinned. Current exceptions (reviewed 2026-12-27): Tempo 3.1.2 (OpenTelemetry
Collector DoS) and Grafana's Tempo plugin (two pseudo-version matches), which expire 2027-01-31; and
Ollama 0.40.26 (shadow-utils, Ubuntu has the fix but no Ollama image carries it yet) and five Go CVEs
published 2026-12-10 in Tempo and Grafana's Prometheus and Tempo plugins (fixed in Go 1.27.5 and
x/net 0.64.0, which no Tempo or Grafana plugin release has yet), which expire 2027-01-15.

## Layout

```text
versions.env                 exact versions of every component
stacks/lite/                 docker compose for the Lite stack
stacks/scale/                docker compose for the Scale stack
stacks/ollama-gpu.yml        NVIDIA GPU for the ollama profile (add with -f)
images/parser/               qaechi-parser image built from PyPI
images/grafana/              Grafana without unused bundled data source plugins
images/sink/                 qaechi-sink image built from PyPI
images/batch/                qaechi-batch image built from PyPI
images/eval/                 qaechi-eval image built from PyPI (eval profile of Lite)
eval/                        your documents and answer sheet for the eval profile, ignored by git
manifests/                   sample batch manifests, mounted into the batch service
images/kafka/, images/postgres/, images/redis/  official images with security fixes not yet released upstream
                             (images/postgres/ also adds pgvector)
images/seaweedfs/            SeaweedFS object store for the lake profile
scripts/batch-smoke.sh       a batch run over the lake: upload, run, report, Parquet, throughput
scripts/crawl-smoke.sh       crawl the sample site, run it, check the page URLs, crawl again (304)
sample-site/                 a static site for the sample-site profile and its crawl spec
config/                      Tempo and Grafana provisioning, and the ollama model download
dashboards/                  Grafana dashboards (JSON, provisioned read-only)
documents/                   sample input, mounted as the parser's source folder (scan.pdf: a scanned page)
scripts/make-scan.py         draws documents/scan.pdf
scripts/smoke.sh             end-to-end check used by CI
scripts/ollama-smoke.sh      the ollama profile with a real model (manual workflow)
scripts/loadtest.py          throughput and latency, Markdown output
```

## License

Apache-2.0. See [LICENSE](LICENSE).
