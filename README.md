# qaechi-stack

Ready-to-run stacks for **[qaechi-parser](https://github.com/qaechi/qaechi-parser)**: the parser,
metrics, traces and Grafana dashboards, wired together. Pick the stack that fits your volume.

[한국어](README.ko.md) | [Docs](https://qaechi.github.io/qaechi-parser/latest/observability/)

| Stack | For | Status |
|---|---|---|
| **Lite** | One parser service with full observability. PoC, small teams, up to a few thousand documents a day | **Available** |
| **Scale** | Kafka, a pool of parser workers and PostgreSQL. Continuous high volume | **Available** |
| **Batch** | A batch coordinator that splits manifests, tracks progress and writes Parquet and pgvector | Planned |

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

Open Grafana at <http://127.0.0.1:3000> (user `admin`). The **Qaechi: parser overview** dashboard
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

## Scale stack

```text
your app ──HTTP──▶ parser API ──job──▶ Kafka (qaechi.parse.jobs, 12 partitions)
                       │                    │
                       │         worker x N processes ──▶ PostgreSQL (jobs, results)
                       │                    └──result event──▶ qaechi.parse.results ──▶ qaechi-sink
                       └──GET /jobs, /results──▶ PostgreSQL          your tables (PostgreSQL, Supabase, ◀──┘
                                                                     MySQL, MongoDB or a webhook)
metrics and traces from every process ──▶ VictoriaMetrics, Tempo ──▶ Grafana
```

```bash
cp .env.example .env        # also set POSTGRES_PASSWORD
docker compose --env-file versions.env --env-file .env -f stacks/scale/docker-compose.yml up -d --build --wait
scripts/smoke.sh scale      # jobs go through Kafka to the workers; checks PostgreSQL and the queue metrics
```

The API is the same as in Lite. Parallel jobs are `QAECHI_WORKER_REPLICAS` (containers, default 2)
times `QAECHI_WORKER_PROCESSES` (consumer processes each, default 2), up to the 12 partitions of the
jobs topic. Redeliveries are skipped, unreadable messages go to `qaechi.parse.jobs.dlq`, and the
dashboard's **Queue** section shows both. How it works:
[Queue mode](https://qaechi.github.io/qaechi-parser/latest/queue-mode/).

**[qaechi-sink](https://github.com/qaechi/qaechi-sink)** writes every finished job, with each value
and its page and quote, to `qaechi_extractions` and `qaechi_extraction_values` in the same
PostgreSQL. To load into your own database instead, set `QAECHI_SINK_TARGET` in `.env` to a
`postgresql://` (Supabase too), `mysql://`, `mongodb://` or `https://` webhook URL.

### Load test

```bash
python3 scripts/loadtest.py --jobs 300 --concurrency 24
```

Documents per minute and p50, p95 and p99 from submit to finished. CI runs it on every change to
the Scale stack and publishes the table in the run summary. The default document takes the parser
route (no LLM), so it measures the platform itself: API, Kafka, workers and the database.

This stack runs one Kafka node and one PostgreSQL instance for a single host. In production use a
three-node Kafka cluster or a managed service such as Amazon MSK, and a managed PostgreSQL; point
the parser at them with the same variables.

## Versions and security

Every component is pinned to an exact version in [`versions.env`](versions.env), the latest stable
release when it was last updated, and checked against the OSV vulnerability database. CI builds and
starts the stack on every change, runs the smoke test, and **scans every image with Trivy, failing
on HIGH or CRITICAL vulnerabilities that have a fix**. A weekly scheduled run catches newly published
CVEs.

| Component | Version |
|---|---|
| qaechi-parser (PyPI, `parse`, `server`, `otel`, `kafka`, `postgres` extras) | 2.2.0 |
| qaechi-sink (PyPI, Scale stack) | 1.0.0 |
| Python base image | 3.13.18-slim |
| VictoriaMetrics | v1.157.0 |
| Grafana Tempo | 3.1.1 (internal network only) |
| Grafana | 13.3.2, rebuilt without the bundled data source plugins the stack never uses |
| Apache Kafka (KRaft, Scale stack) | 4.4.0, rebuilt with Alpine updates and patched lz4-java 1.11.4 and snappy-java 1.1.10.9 |
| PostgreSQL (Scale stack) | 19.0 (Alpine 3.24), rebuilt with Alpine updates, runs as `postgres` without gosu |

Unused bundled Grafana plugins are removed in [`images/grafana`](images/grafana/Dockerfile), which
clears most findings at the source. Findings that no released upstream version has fixed yet are
listed in [`.trivyignore.yaml`](.trivyignore.yaml), each scoped to one file, with a reason and an
expiry date. When an entry expires the scan fails again, and entries are removed as soon as a fixed
release is pinned. Current exceptions (reviewed 2026-11-30, expire 2026-12-31): Tempo 3.1.1
(go-jose, x/net DoS) and Grafana's Tempo plugin (x/net DoS, two pseudo-version matches).

## Layout

```text
versions.env                 exact versions of every component
stacks/lite/                 docker compose for the Lite stack
stacks/scale/                docker compose for the Scale stack
images/parser/               qaechi-parser image built from PyPI
images/grafana/              Grafana without unused bundled data source plugins
images/sink/                 qaechi-sink image built from PyPI
images/kafka/, images/postgres/  official images with security fixes not yet released upstream
config/                      Tempo and Grafana provisioning
dashboards/                  Grafana dashboards (JSON, provisioned read-only)
documents/                   sample input, mounted as the parser's source folder
scripts/smoke.sh             end-to-end check used by CI
scripts/loadtest.py          throughput and latency, Markdown output
```

## License

Apache-2.0. See [LICENSE](LICENSE).
