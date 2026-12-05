# qaechi-stack

Ready-to-run stacks for **[qaechi-parser](https://github.com/qaechi/qaechi-parser)**: the parser,
metrics, traces and Grafana dashboards, wired together. Pick the stack that fits your volume.

[한국어](README.ko.md) | [Docs](https://qaechi.github.io/qaechi-parser/latest/observability/)

| Stack | For | Status |
|---|---|---|
| **Lite** | One parser service with full observability. PoC, small teams, up to a few thousand documents a day | **Available** |
| **Scale** | Kafka, a pool of parser workers, PostgreSQL and Redis. Continuous high volume | **Available** |
| **Batch** | qaechi-batch on the Scale stack: archives of thousands of files as runs, with retries, progress and a report per run | **Available** (in Scale) |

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
| Evidence quality | Share of values with verified quotes, `null` values, quotes not in the source, grounded results |
| Traces | Recent jobs from Tempo; open one to see every step as a span |

Put your documents in `documents/` (mounted read-only as the parser's source folder) and call the
API as in the [samples](https://github.com/qaechi/qaechi-examples). Everything is published on
loopback only; VictoriaMetrics and Tempo stay on the internal network.

Lite runs without Redis. To keep model calls under your provider's limits, set `QAECHI_LLM_RPM`
and `QAECHI_LLM_TPM` in `.env`; the one parser process enforces them itself. `QAECHI_CACHE=on`
reuses results for the same file and request from that process's memory.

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

### Outbox relay (enterprise profile)

When a parse request must never be lost, your service writes it to the `qaechi_outbox` table in
the same transaction as its own row, with [qaechi-outbox](https://github.com/qaechi/qaechi-outbox)
(Python) or `io.github.qaechi:qaechi-outbox` (Java). The `enterprise` profile adds the relay that
sends each committed row to Kafka:

```text
your transaction ──INSERT──▶ qaechi_outbox ──WAL──▶ cdc-relay (Kafka Connect + Debezium) ──▶ qaechi.parse.jobs ──▶ workers
```

Set `QAECHI_CDC_PASSWORD` in `.env` and start with `--profile enterprise` (or add it to
`COMPOSE_PROFILES`). PostgreSQL runs with `wal_level=logical`, which the profile needs and which
changes nothing else.

| Service | What it does |
|---|---|
| `cdc-init` | Creates `qaechi_outbox`, the publication `qaechi_outbox_pub` (that table only) and the user `qaechi_cdc` (REPLICATION, read on that table only), then exits. Safe to run again: [`config/postgres/cdc-init.sql`](config/postgres/cdc-init.sql) |
| `cdc-topics` | Creates the relay's heartbeat topic, then exits |
| `cdc-relay` | Kafka Connect (the stack's Kafka image) with only the [Debezium PostgreSQL connector](https://debezium.io/documentation/reference/stable/connectors/postgresql.html) 3.7.1 and its outbox EventRouter. The connector is [`config/debezium/qaechi-outbox.json`](config/debezium/qaechi-outbox.json), registered at start: `aggregatetype` is the topic, `aggregateid` (the `documentId`) the key, `payload` the `JobMessage` as plain JSON, `traceparent` a header |
| `cdc-lag` | Sends the replication slot's lag and state to VictoriaMetrics every 15 s |

- **At least once.** After a crash the relay may send a row again; the message keeps its job ID
  and a worker skips a job it has already finished, so there is one result. The relay keeps its
  position in `qaechi.cdc.offsets` (with its configuration and status in `qaechi.cdc.configs` and
  `qaechi.cdc.status`) and continues there after a restart.
- **Only inserts.** Updates, deletes (`purge()`, delete-after-insert) and tombstones make no
  message.
- **Lag.** A replication slot keeps WAL until the relay confirms it, so a stopped relay fills the
  disk. The **Qaechi: outbox relay** dashboard shows the lag, and the Grafana alert **Outbox relay
  lag** fires when more than 1 GiB is held for 15 minutes (add a contact point in Grafana to be
  notified). If you remove the relay for good, drop the slot:
  `select pg_drop_replication_slot('qaechi_outbox')`.
- **Your own database.** Run `cdc-init.sql` there as the table owner with
  `psql -v cdc_password=... -f config/postgres/cdc-init.sql`, set `wal_level=logical` (on Amazon
  RDS: `rds.logical_replication=1`), and point the relay at it with `QAECHI_CDC_DATABASE_HOST`,
  `_PORT` and `_NAME`. Already running Kafka Connect (Amazon MSK Connect too)? Install the
  Debezium PostgreSQL plugin there and create the same connector from
  [`config/debezium/qaechi-outbox.json`](config/debezium/qaechi-outbox.json), with the worker
  settings of [`connect-distributed.properties`](config/debezium/connect-distributed.properties)
  (plain string keys and headers, JSON values without schemas).

`scripts/smoke.sh scale` checks the whole path when the profile is on: a request written with
qaechi-outbox in a transaction is parsed, a rolled-back one never reaches Kafka, the same row
again gives no second result, a purge sends nothing, the Kafka message has the plain key and the
writer's `traceparent`, and the worker's spans join the writer's trace in Tempo.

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
| qaechi-parser (PyPI, `parse`, `server`, `otel`, `kafka`, `postgres`, `redis` extras) | 2.6.2 |
| qaechi-sink (PyPI, Scale stack) | 1.3.0 |
| qaechi-batch (PyPI, `server`, `s3`, `otel` extras, Scale stack) | 0.2.0 |
| Python base image | 3.13.18-slim |
| VictoriaMetrics | v1.157.0 |
| Grafana Tempo | 3.1.1 (internal network only) |
| Grafana | 13.3.2, rebuilt without the bundled data source plugins the stack never uses |
| Apache Kafka (KRaft, Scale stack) | 4.4.0, rebuilt with Alpine updates and patched lz4-java 1.11.4 and snappy-java 1.1.10.9 |
| PostgreSQL (Scale stack) | 19.0 (Alpine 3.24), rebuilt with Alpine updates, runs as `postgres` without gosu |
| pgvector (in the PostgreSQL image) | 0.8.7, built from the release source checked by SHA-256 |
| SeaweedFS (Scale stack, `lake` profile) | 4.56 (Alpine), rebuilt with Alpine updates, S3 API on loopback |
| Redis (Scale stack) | 8.12.0 (Alpine 3.23), rebuilt with Alpine updates, runs as `redis`, internal network only |
| Debezium PostgreSQL connector (Scale stack, `enterprise` profile) | 3.7.1.Final, in Kafka Connect on the Kafka image above, plugin checked by SHA-256, internal network only |

Unused bundled Grafana plugins are removed in [`images/grafana`](images/grafana/Dockerfile), which
clears most findings at the source. Findings that no released upstream version has fixed yet are
listed in [`.trivyignore.yaml`](.trivyignore.yaml), each scoped to one file, with a reason and an
expiry date. When an entry expires the scan fails again, and entries are removed as soon as a fixed
release is pinned. Current exceptions (reviewed 2026-12-04, expire 2027-01-31): Tempo 3.1.1
(go-jose, x/net and OpenTelemetry Collector DoS), Grafana's Tempo plugin (x/net DoS, two
pseudo-version matches) and the Grafana binary (OpenFGA, used only by an authorization engine this
stack does not turn on).

## Layout

```text
versions.env                 exact versions of every component
stacks/lite/                 docker compose for the Lite stack
stacks/scale/                docker compose for the Scale stack
images/parser/               qaechi-parser image built from PyPI
images/grafana/              Grafana without unused bundled data source plugins
images/sink/                 qaechi-sink image built from PyPI
images/batch/                qaechi-batch image built from PyPI
manifests/                   sample batch manifests, mounted into the batch service
images/kafka/, images/postgres/, images/redis/  official images with security fixes not yet released upstream
                             (images/kafka/ also builds the Connect image of the outbox relay)
                             (images/postgres/ also adds pgvector)
images/seaweedfs/            SeaweedFS object store for the lake profile
scripts/batch-smoke.sh       a batch run over the lake: upload, run, report, Parquet, throughput
config/debezium/             the outbox relay: Kafka Connect worker settings and the Debezium connector
config/postgres/             outbox table, publication and relay user; slot lag metrics
config/                      Tempo and Grafana provisioning (dashboards, the outbox lag alert)
dashboards/                  Grafana dashboards (JSON, provisioned read-only)
documents/                   sample input, mounted as the parser's source folder
scripts/smoke.sh             end-to-end check used by CI
scripts/loadtest.py          throughput and latency, Markdown output
```

## License

Apache-2.0. See [LICENSE](LICENSE).
