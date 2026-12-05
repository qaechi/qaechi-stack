# qaechi-stack

**[qaechi-parser](https://github.com/qaechi/qaechi-parser)**를 바로 띄울 수 있는 스택 모음입니다.
파서, 지표, trace, Grafana 대시보드가 함께 연결되어 있습니다. 처리량에 맞는 스택을 고르세요.

[English](README.md) | [문서](https://qaechi.github.io/qaechi-parser/latest/observability/)

| 스택 | 대상 | 상태 |
|---|---|---|
| **Lite** | 파서 서비스 1개 + 전체 관측성. PoC, 작은 팀, 하루 수천 건 이하 | **사용 가능** |
| **Scale** | Kafka, 파서 worker 여러 개, PostgreSQL, Redis. 상시 대용량 | **사용 가능** |
| **Batch** | Scale 스택의 qaechi-batch. 수천 개 파일을 실행 단위로 처리하고 재시도, 진행률, 실행별 리포트 제공 | **사용 가능**(Scale에 포함) |

## Lite 스택

```text
내 앱 ──HTTP──▶ qaechi-parser ──OTLP 지표──▶ VictoriaMetrics ──▶ Grafana (대시보드)
                              └─OTLP trace──▶ Tempo ───────────┘
```

```bash
cp .env.example .env        # QAECHI_INTERNAL_TOKEN, GRAFANA_ADMIN_PASSWORD 설정
docker compose --env-file versions.env --env-file .env -f stacks/lite/docker-compose.yml up -d --build --wait
scripts/smoke.sh            # 문서 5개를 파싱하고 지표, trace, 대시보드를 확인
```

Grafana(<http://127.0.0.1:3000>, 사용자 `admin`)를 열면 **qaechi: parser overview** 대시보드가 홈으로
나옵니다.

| 영역 | 보여 주는 것 |
|---|---|
| 처리량 | 기간 내 작업 수, 성공률, p95, 토큰 0개 작업 비율(파서 경로), 분당 작업 수 |
| 지연 | 작업 p50, p95, 단계별 p95(fetch, load, chunk, extract, grade, save) |
| 근거 품질 | 인용이 확인된 값의 비율, `null` 값, 원문에 없는 인용, 근거가 확인된 결과 비율 |
| Trace | Tempo의 최근 작업. 하나를 열면 모든 단계가 span으로 보임 |

문서는 `documents/`에 넣으세요. 파서의 소스 폴더로 읽기 전용 연결됩니다. API 호출은
[샘플](https://github.com/qaechi/qaechi-examples/blob/main/README.ko.md)과 같습니다. 외부에는 loopback으로만
열리고, VictoriaMetrics와 Tempo는 내부망에만 있습니다.

Lite는 Redis 없이 동작합니다. 모델 호출을 제공자 한도 안에 두려면 `.env`에 `QAECHI_LLM_RPM`,
`QAECHI_LLM_TPM`을 설정하세요. 파서 프로세스 하나가 직접 한도를 지킵니다. `QAECHI_CACHE=on`이면 같은
파일과 요청의 결과를 그 프로세스 메모리에서 재사용합니다.

## Scale 스택

```text
내 앱 ──HTTP──▶ parser API ──작업──▶ Kafka (qaechi.parse.jobs, 파티션 12)
                    │                    │
                    │         worker x N 프로세스 ──▶ PostgreSQL (작업, 결과)
                    │                    ├──캐시, 호출 한도──▶ Redis (API와 공유)
                    │                    └──결과 이벤트──▶ qaechi.parse.results ──▶ qaechi-sink
                    └──GET /jobs, /results──▶ PostgreSQL       내 테이블 (PostgreSQL, Supabase, ◀──┘
                                                               MySQL, MongoDB, webhook)
manifest ──▶ qaechi-batch ──작업──▶ 같은 토픽, 결과 ──▶ PostgreSQL의 실행 기록 ──▶ 실행별 리포트
모든 프로세스의 지표와 trace ──▶ VictoriaMetrics, Tempo ──▶ Grafana
```

```bash
cp .env.example .env        # POSTGRES_PASSWORD도 설정
docker compose --env-file versions.env --env-file .env -f stacks/scale/docker-compose.yml up -d --build --wait
scripts/smoke.sh scale      # 작업이 Kafka를 거쳐 worker로 가는지, PostgreSQL, 큐 지표, 캐시 적중, 배치 실행까지 확인
```

API는 Lite와 같습니다. 동시 처리 작업 수는 `QAECHI_WORKER_REPLICAS`(컨테이너 수, 기본 2) 곱하기
`QAECHI_WORKER_PROCESSES`(컨테이너당 consumer 프로세스 수, 기본 2)이고, 작업 토픽의 파티션 12개가
상한입니다. 재전달은 건너뛰고, 읽을 수 없는 메시지는 `qaechi.parse.jobs.dlq`로 보내며, 대시보드의
**Queue** 영역에서 둘 다 볼 수 있습니다. 동작 방식:
[큐 모드](https://qaechi.github.io/qaechi-parser/latest/ko/queue-mode/).

API와 모든 worker는 **Redis** 하나를 함께 씁니다.

- **결과 캐시**(이 스택에서는 기본으로 켜짐, `QAECHI_CACHE`): 같은 요청으로 이미 처리한 파일은 어느
  프로세스가 작업을 받든 다시 추출하지 않고 저장된 결과를 돌려줍니다. 항목은
  `QAECHI_CACHE_TTL_SECONDS`(기본 하루) 뒤 만료되고, `REDIS_MAXMEMORY`(기본 256MB)를 넘으면 가장 오래
  쓰지 않은 항목부터 지웁니다.
- **모델 호출 한도**(`QAECHI_LLM_RPM`, `QAECHI_LLM_TPM`, 기본 꺼짐): 한도가 모든 프로세스 합계에
  적용되므로 worker 수로 나누지 말고 제공자 한도보다 조금 낮게 설정하세요.

Redis는 디스크에 아무것도 남기지 않으므로 재시작하면 캐시가 비어 있습니다. `GET /health`의 `cache`,
`llm_rate_limit`에서 상태를 볼 수 있습니다. 자세한 내용:
[캐시와 호출 한도](https://qaechi.github.io/qaechi-parser/latest/ko/caching-and-rate-limits/).

**[qaechi-sink](https://github.com/qaechi/qaechi-sink/blob/main/README.ko.md)**가 끝난 작업마다 값과
페이지, 인용을 같은 PostgreSQL의 `qaechi_extractions`, `qaechi_extraction_values`에 씁니다. 내 DB로
적재하려면 `.env`의 `QAECHI_SINK_TARGET`을 `postgresql://`(Supabase 포함), `mysql://`, `mongodb://`,
또는 `https://` webhook 주소로 바꾸세요. sink 지표(`qaechi_sink_*`: 적재, DLQ, 재시도)도 다른 지표와 함께
VictoriaMetrics로 갑니다.

PostgreSQL 이미지에는 [pgvector](https://github.com/pgvector/pgvector)가 들어 있습니다. `--profile vectors`로
시작하면 `sink-vectors`가 추가되어, 검증된 값마다 임베딩을 하나씩 `qaechi_evidence_vectors`에 씁니다.
그러면 어시스턴트가 의미로 검색하면서도 페이지와 인용문을 근거로 댈 수 있습니다. OpenAI 호환 임베딩 API라면
무엇이든 되며, `.env`에 `QAECHI_SINK_EMBEDDING_URL`, `_MODEL`, `_DIM`, `_API_KEY`를 설정합니다(키를 비우면
`OPENAI_API_KEY`). 자세한 내용:
[qaechi-sink 근거 벡터](https://github.com/qaechi/qaechi-sink/blob/main/README.ko.md#근거-벡터-pgvector).

`--profile lake`(또는 `.env`의 `COMPOSE_PROFILES=lake`)로 시작하면 같은 호스트에 객체 저장소가 추가됩니다.
[SeaweedFS](https://github.com/seaweedfs/seaweedfs)(Apache-2.0)가 `http://127.0.0.1:8333`에서 S3 API를 열고
`qaechi-docs`, `qaechi-lake` 버킷을 만들며, `sink-parquet`가 모든 결과를 `s3://qaechi-lake/sink/` 아래
Parquet으로 써서 DuckDB, Athena, Spark에서 읽을 수 있습니다. 먼저 `.env`에 `S3_ACCESS_KEY`,
`S3_SECRET_KEY`를 설정하세요. 없으면 SeaweedFS가 시작하지 않습니다. 디스크 하나에 프로세스 하나로 도는
구성이므로, 더 큰 규모는 `QAECHI_S3_ENDPOINT_URL`을 AWS S3, Cloudflare R2, SeaweedFS 클러스터로 바꾸세요.
(MinIO는 2026년에 저장소가 보관 처리되어 쓰지 않습니다.)

```bash
aws s3 ls s3://qaechi-lake/sink/ --recursive --endpoint-url http://127.0.0.1:8333
```

문서를 `documents/` 대신 레이크에서 읽고 배치 manifest와 리포트도 레이크에 두려면 `.env.example`의 S3 설정
(`QAECHI_SOURCE_S3=s3://qaechi-docs`, `QAECHI_S3_ENDPOINT_URL=http://seaweedfs:8333`,
`QAECHI_BATCH_SOURCE_ROOT`, `QAECHI_BATCH_REPORT_URI=s3://qaechi-lake/reports`)을 추가하세요. 그러면 소스는
`qaechi-docs` 버킷의 키가 됩니다. `scripts/batch-smoke.sh [문서 수]`가 이 구성을 처음부터 끝까지 확인합니다.
서로 다른 장부 파일과 manifest를 올리고, `qaechi-batch submit --wait`으로 실행한 뒤, 리포트와 Parquet 행을
확인하고 분당 처리 문서 수를 출력합니다. CI는 변경마다 문서 200개로 이 스크립트를 돌립니다(`batch` 작업).

### Outbox 릴레이 (enterprise profile)

파싱 요청이 절대 사라지면 안 되는 업무라면, 서비스가 자기 행과 같은 트랜잭션 안에서 `qaechi_outbox` 테이블에
요청을 씁니다. Python은 [qaechi-outbox](https://github.com/qaechi/qaechi-outbox), Java는
`io.github.qaechi:qaechi-outbox`를 사용합니다. `enterprise` profile은 커밋된 행을 Kafka로 보내는 릴레이를
추가합니다.

```text
업무 트랜잭션 ──INSERT──▶ qaechi_outbox ──WAL──▶ cdc-relay (Kafka Connect + Debezium) ──▶ qaechi.parse.jobs ──▶ worker
```

`.env`에 `QAECHI_CDC_PASSWORD`를 설정하고 `--profile enterprise`로 기동합니다(`COMPOSE_PROFILES`에 추가해도
됩니다). PostgreSQL은 `wal_level=logical`로 실행됩니다. 이 profile에 필요한 설정이며 다른 동작은 바뀌지 않습니다.

| 서비스 | 하는 일 |
|---|---|
| `cdc-init` | `qaechi_outbox` 테이블, 그 테이블만 담은 publication `qaechi_outbox_pub`, 사용자 `qaechi_cdc`(REPLICATION, 그 테이블 읽기만)를 만들고 종료합니다. 다시 실행해도 안전합니다: [`config/postgres/cdc-init.sql`](config/postgres/cdc-init.sql) |
| `cdc-topics` | 릴레이의 heartbeat 토픽을 만들고 종료합니다 |
| `cdc-relay` | 스택의 Kafka 이미지로 실행하는 Kafka Connect. [Debezium PostgreSQL 커넥터](https://debezium.io/documentation/reference/stable/connectors/postgresql.html) 3.7.1과 outbox EventRouter만 설치되어 있습니다. 커넥터 설정은 [`config/debezium/qaechi-outbox.json`](config/debezium/qaechi-outbox.json)이며 기동할 때 등록합니다. `aggregatetype`은 토픽, `aggregateid`(`documentId`)는 키, `payload`는 일반 JSON인 `JobMessage`, `traceparent`는 헤더가 됩니다 |
| `cdc-lag` | 복제 슬롯의 지연과 상태를 15초마다 VictoriaMetrics로 보냅니다 |

- **최소 한 번 전달.** 장애 뒤 릴레이가 같은 행을 다시 보낼 수 있습니다. 메시지의 작업 ID가 같고 worker는
  이미 끝낸 작업을 건너뛰므로 결과는 한 건입니다. 릴레이는 위치를 `qaechi.cdc.offsets`에(설정과 상태는
  `qaechi.cdc.configs`, `qaechi.cdc.status`에) 저장하고 재시작 후 그 위치부터 이어갑니다.
- **INSERT만.** UPDATE, DELETE(`purge()`, delete-after-insert), tombstone은 메시지를 만들지 않습니다.
- **지연.** 복제 슬롯은 릴레이가 확인할 때까지 WAL을 남겨 두므로, 릴레이가 멈추면 디스크가 찹니다.
  **Qaechi: outbox relay** 대시보드가 지연을 보여 주고, 1 GiB 넘게 15분 동안 쌓이면 Grafana 경고
  **Outbox relay lag**가 울립니다(알림을 받으려면 Grafana에서 contact point를 추가하십시오). 릴레이를 영구히
  없앨 때는 슬롯도 지우십시오: `select pg_drop_replication_slot('qaechi_outbox')`.
- **업무 데이터베이스에 붙일 때.** 테이블 소유자로 `psql -v cdc_password=... -f config/postgres/cdc-init.sql`을
  실행하고, `wal_level=logical`(Amazon RDS는 `rds.logical_replication=1`)을 설정한 뒤
  `QAECHI_CDC_DATABASE_HOST`, `_PORT`, `_NAME`으로 릴레이를 그 데이터베이스에 연결합니다. 이미 Kafka Connect(Amazon
  MSK Connect 포함)를 운영 중이면 그곳에 Debezium PostgreSQL 플러그인을 설치하고
  [`config/debezium/qaechi-outbox.json`](config/debezium/qaechi-outbox.json)으로 같은 커넥터를 만듭니다. worker 설정은
  [`connect-distributed.properties`](config/debezium/connect-distributed.properties)를 따릅니다(키와 헤더는 일반 문자열,
  값은 스키마 없는 JSON).

profile이 켜져 있으면 `scripts/smoke.sh scale`이 전 과정을 확인합니다. qaechi-outbox로 트랜잭션 안에서 쓴
요청이 파싱되고, 롤백한 요청은 Kafka에 가지 않으며, 같은 행이 다시 와도 결과는 한 건이고, 정리(purge)는
메시지를 만들지 않습니다. Kafka 메시지의 키와 `traceparent` 헤더가 쓴 그대로인지, worker의 span이 쓴 쪽의
트레이스에 Tempo에서 이어지는지도 확인합니다.

### 배치 실행

**[qaechi-batch](https://github.com/qaechi/qaechi-batch)**(포트 3200)는 문서 보관소 전체를 하나의
실행으로 처리합니다. manifest를 받아 문서마다 같은 Kafka 토픽에 작업을 보내고, 결과를 추적하며,
오류 코드에 따라 재시도하고, 타임아웃, 일시정지, 취소를 지원하며, 실행마다 리포트(JSON, CSV, HTML)를
`batch-reports` 볼륨에 남깁니다. manifest는 `manifests/`(컨테이너의 `/manifests`)에, 원본 문서는
`documents/`에 둡니다.

```bash
export QAECHI_BATCH_URL=http://127.0.0.1:3200 QAECHI_INTERNAL_TOKEN=...   # .env의 값
pip install qaechi-batch
qaechi-batch submit /manifests/smoke.jsonl --spec spec.yaml --run-id archive-1 --wait
qaechi-batch report archive-1
```

결과는 다른 작업처럼 qaechi-sink를 거쳐 내 테이블에도 적재됩니다. 배치 실행은 API 요청과 같은 worker를 씁니다. `QAECHI_BATCH_MAX_IN_FLIGHT`(기본 1000)가 토픽에 동시에
올라가는 배치 작업 수를 제한하므로, 큰 실행이 API 요청을 밀어내지 않습니다. overview 대시보드의
**Batch runs** 구역에서 합계를 봅니다. 리포트를 S3에 쓰려면 `QAECHI_BATCH_REPORT_URI=s3://bucket/prefix`를
설정하세요.

**qaechi: batch runs** 대시보드(overview에서 링크)에서 실행을 더 자세히 봅니다.

| 구역 | 패널 |
|---|---|
| Runs | 진행 중인 실행, 대기 중이거나 처리 중인 문서, 끝난 실행과 실패가 있는 실행, 실행 p95 |
| Flow | 분당 발행, 완료 문서, 열린 문서, 결과별 추이 |
| Quality | 실패 비율, 재시도, 타임아웃, 근거 판정(grounded) |
| Performance | parser 작업 소요 시간 p50, p95, worker 처리 메시지 |
| Loading | 대상별 qaechi-sink 적재, sink DLQ, 재시도, Parquet flush 시간, 근거 벡터 |
| Coordinator health | 리포트 기록과 실패, 백그라운드 루프 재시작 |

지표에는 실행 ID가 없어서 대시보드는 모든 실행을 합쳐 보여 줍니다. 실행 하나는 `qaechi-batch status <runId>`,
`qaechi-batch items <runId> --status failed`, 그 실행의 리포트로 봅니다. `scripts/smoke.sh scale`이
대시보드의 모든 쿼리를 실행하고 주요 패널에 데이터가 있는지 확인합니다.

### 부하 테스트

```bash
python3 scripts/loadtest.py --jobs 300 --concurrency 24
```

분당 문서 수와 제출부터 완료까지의 p50, p95, p99를 보여 줍니다. CI가 Scale 스택이 바뀔 때마다 실행해
run 요약에 표를 올립니다. 기본 문서는 파서 경로(LLM 없음)를 타므로 플랫폼 자체(API, Kafka, worker,
DB)의 성능을 잽니다. 결과 캐시가 켜져 있으면 첫 작업 이후는 모두 Redis에서 응답하므로, 매 작업의
추출까지 재려면 `.env`에 `QAECHI_CACHE=off`를 설정하세요.

이 스택은 한 서버용으로 Kafka 노드 1개, PostgreSQL 1개, Redis 1개를 띄웁니다. 운영 환경에서는 3노드 Kafka
클러스터나 Amazon MSK 같은 관리형 서비스, 관리형 PostgreSQL, Amazon ElastiCache 같은 Redis 호환 관리형
서비스를 쓰고 같은 환경 변수(`QAECHI_REDIS_URL`, TLS는 `rediss://`)로 연결하세요.

## 버전과 보안

릴리스는 날짜로 태그를 붙입니다(CalVer `YYYY.MM.N`, 예: `2026.12.0`). 릴리스 하나는 함께 검증한 정확한 버전
묶음이므로, 그 태그를 checkout하면 나중에도 같은 스택을 다시 띄울 수 있습니다.

모든 구성 요소는 [`versions.env`](versions.env)에 정확한 버전으로 고정합니다. 갱신 시점의 최신 안정 버전을
쓰고, OSV 취약점 DB로 확인합니다. CI는 변경마다 스택을 실제로 띄워 smoke 테스트를 돌리고,
**모든 이미지를 Trivy로 스캔해 수정 가능한 HIGH, CRITICAL 취약점이 있으면 실패**합니다. 매일 main과 최신
릴리스를 다시 스캔해 새로 공개된 취약점을 찾고, 수정 가능한 항목마다 issue를 엽니다. 새 버전이 나오면
Renovate가 구성 요소마다 PR을 하나씩 열어 구성 요소 하나만 올려서 릴리스할 수 있습니다.

| 구성 요소 | 버전 |
|---|---|
| qaechi-parser (PyPI, `parse`, `server`, `otel`, `kafka`, `postgres`, `redis` extras) | 2.6.2 |
| qaechi-sink (PyPI, Scale 스택) | 1.3.0 |
| qaechi-batch (PyPI, `server`, `s3`, `otel` extra, Scale 스택) | 0.2.0 |
| Python 베이스 이미지 | 3.13.18-slim |
| VictoriaMetrics | v1.157.0 |
| Grafana Tempo | 3.1.1 (내부망 전용) |
| Grafana | 13.3.2, 쓰지 않는 번들 데이터 소스 플러그인을 지워 다시 빌드 |
| Apache Kafka (KRaft, Scale 스택) | 4.4.0, Alpine 업데이트와 수정판 lz4-java 1.11.4, snappy-java 1.1.10.9로 다시 빌드 |
| PostgreSQL (Scale 스택) | 19.0 (Alpine 3.24), Alpine 업데이트로 다시 빌드, gosu 없이 `postgres` 사용자로 실행 |
| pgvector (PostgreSQL 이미지 안) | 0.8.7. 릴리스 소스를 SHA-256으로 확인해 빌드 |
| SeaweedFS (Scale 스택, `lake` 프로필) | 4.56 (Alpine), Alpine 업데이트로 다시 빌드, S3 API는 loopback만 |
| Redis (Scale 스택) | 8.12.0 (Alpine 3.23), Alpine 업데이트로 다시 빌드, `redis` 사용자로 실행, 내부망 전용 |
| Debezium PostgreSQL 커넥터 (Scale 스택, `enterprise` profile) | 3.7.1.Final, 위 Kafka 이미지의 Kafka Connect에 설치, 플러그인 SHA-256 확인, 내부망 전용 |

쓰지 않는 Grafana 번들 플러그인은 [`images/grafana`](images/grafana/Dockerfile)에서 지워서 대부분의 취약점을
원천적으로 없앱니다. 아직 어떤 정식 릴리스에서도 수정되지 않은 항목만 [`.trivyignore.yaml`](.trivyignore.yaml)에
파일 단위 범위, 사유, 만료일과 함께 적습니다. 만료되면 스캔이 다시 실패하고, 수정 버전을 고정하는 즉시
항목을 지웁니다. 현재 예외(2026-12-04 검토, 2027-01-31 만료): Tempo 3.1.1(go-jose, x/net,
OpenTelemetry Collector DoS), Grafana의 Tempo 플러그인(x/net DoS, pseudo-version 오탐 2건),
Grafana 바이너리(OpenFGA, 이 스택에서 켜지 않는 권한 엔진에서만 사용).

## 구조

```text
versions.env                 모든 구성 요소의 정확한 버전
stacks/lite/                 Lite 스택 docker compose
stacks/scale/                Scale 스택 docker compose
images/parser/               PyPI에서 설치하는 qaechi-parser 이미지
images/grafana/              쓰지 않는 번들 데이터 소스 플러그인을 지운 Grafana
images/sink/                 PyPI에서 설치하는 qaechi-sink 이미지
images/batch/                PyPI에서 설치하는 qaechi-batch 이미지
manifests/                   배치 manifest 예시. batch 서비스에 마운트
images/kafka/, images/postgres/, images/redis/  아직 공식 이미지에 없는 보안 수정을 더한 이미지
                             (images/postgres/는 pgvector도 추가, images/kafka/는 outbox 릴레이의 Connect 이미지도 빌드)
images/seaweedfs/            lake 프로필의 SeaweedFS 객체 저장소
scripts/batch-smoke.sh       레이크 위 배치 실행: 업로드, 실행, 리포트, Parquet, 처리율
config/debezium/             outbox 릴레이: Kafka Connect worker 설정과 Debezium 커넥터
config/postgres/             outbox 테이블, publication, 릴레이 사용자, 슬롯 지연 지표
config/                      Tempo, Grafana 설정(대시보드, outbox 지연 경고)
dashboards/                  Grafana 대시보드 (JSON, 읽기 전용으로 자동 등록)
documents/                   샘플 입력, 파서의 소스 폴더로 연결
scripts/smoke.sh             CI가 쓰는 종단 간 점검
scripts/loadtest.py          처리량과 지연 측정, Markdown 출력
```

## 라이선스

Apache-2.0. [LICENSE](LICENSE)를 참고하세요.
