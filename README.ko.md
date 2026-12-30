# qaechi-stack

**[qaechi-parser](https://github.com/qaechi/qaechi-parser)**를 바로 띄울 수 있는 스택 모음입니다.
파서, 지표, trace, Grafana 대시보드가 함께 연결되어 있습니다. 처리량에 맞는 스택을 고르세요.

[English](README.md) | [문서](https://qaechi.github.io/qaechi-parser/latest/observability/)

| 스택 | 대상 | 상태 |
|---|---|---|
| **Lite** | 파서 서비스 1개 + 전체 관측성. PoC, 작은 팀, 하루 수천 건 이하 | **사용 가능** |
| **Scale** | Kafka, 파서 worker 여러 개, PostgreSQL, Redis. 상시 대용량 | **사용 가능** |
| **Batch** | Scale 스택의 qaechi-batch. 수천 개 파일을 실행 단위로 처리하고 재시도, 진행률, 실행별 리포트 제공 | **사용 가능**(Scale에 포함) |
| **Enterprise** | 업무 트랜잭션 연계, Kubernetes 운영, 폐쇄망 | [도입 문의](https://qaechi.github.io/ko/enterprise/) |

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
| 모델 호출 | 공급자와 모델별 분당 토큰 수, 호출 한 번의 p95 시간 |
| 근거 품질 | 인용이 확인된 값의 비율, `null` 값, 원문에 없는 인용, 근거가 확인된 결과 비율 |
| Trace | Tempo의 최근 작업. 하나를 열면 모든 단계가 span으로 보임 |

문서는 `documents/`에 넣으세요. 파서의 소스 폴더로 읽기 전용 연결됩니다. API 호출은
[샘플](https://github.com/qaechi/qaechi-examples/blob/main/README.ko.md)과 같습니다. 외부에는 loopback으로만
열리고, VictoriaMetrics와 Tempo는 내부망에만 있습니다.

Lite는 Redis 없이 동작합니다. 모델 호출을 제공자 한도 안에 두려면 `.env`에 `QAECHI_LLM_RPM`,
`QAECHI_LLM_TPM`을 설정하세요. 파서 프로세스 하나가 직접 한도를 지킵니다. `QAECHI_CACHE=on`이면 같은
파일과 요청의 결과를 그 프로세스 메모리에서 재사용합니다.

### 내 문서로 측정

Lite의 `eval` 프로필은 이 스택의 파서 버전과 모델 설정으로
[qaechi-eval](https://github.com/qaechi/qaechi-eval)을 실행합니다. 문서와 정답지(`cases.json`)를 `eval/`에
넣으세요. 이 폴더의 파일은 git에 올라가지 않습니다.

```bash
compose="docker compose --env-file versions.env --env-file .env -f stacks/lite/docker-compose.yml"
$compose run --rm --build eval run cases.json -o results/before.jsonl
$compose run --rm eval score cases.json results/before.jsonl
```

Linux에서는 `eval/`에 쓸 수 있도록 `--rm` 뒤에 `--user "$(id -u)"`를 더합니다. Scale과 Batch도 같은 파서와
모델을 씁니다. 모델을 바꾸거나 대량 실행을 시작하기 전에 Lite에서 측정하세요.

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

worker와 sink는 health 포트(`GET /health`, worker 8081, sink 8082)로 컨테이너 상태를 보고하므로, consumer가
멈춘 컨테이너는 `docker compose ps`에 `unhealthy`로 나옵니다. 로그는 기본이 텍스트이고, `.env`에
`QAECHI_LOG_FORMAT=json`을 설정하면 모든 서비스가 job, run, trace ID가 담긴 JSON 한 줄씩을 남겨 Loki나
Elasticsearch 같은 로그 플랫폼으로 바로 보낼 수 있습니다.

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

### 웹 페이지

`qaechi-batch crawl`은 웹 페이지를 manifest로 바꿉니다. 페이지와 링크된 첨부 파일을 소스 저장소에 저장하고,
문서마다 페이지 URL(`sourceUrl`)을 담은 행을 씁니다. parser는 URL을 직접 가져오지 않고 저장된 사본만 읽으며,
모든 결과에 페이지 URL과 값마다 페이지 안 위치(`provenance.locator`)가 남습니다. `--profile sample-site`로
시작하면 스택 네트워크 안에 작은 정적 사이트(`http://sample-site:8080`, [`sample-site/`](sample-site/README.md))가
떠서 호스트 밖으로 나가지 않고 시험할 수 있습니다.

```bash
docker compose ... exec -T batch sh -c 'cat > /tmp/crawl.yaml && qaechi-batch crawl --spec /tmp/crawl.yaml   --out s3://qaechi-docs/crawl/ --manifest s3://qaechi-docs/manifests/site.jsonl' < sample-site/crawl.yaml
qaechi-batch submit s3://qaechi-docs/manifests/site.jsonl --wait
```

`scripts/crawl-smoke.sh`가 위의 레이크 설정으로 처음부터 끝까지 확인합니다. 크롤링 결과에 페이지 4개와 링크된
CSV가 들어가고 `noindex` 초안과 robots.txt가 막은 페이지는 빠지는지, 실행 결과가 PostgreSQL에 페이지 URL과
함께 저장되는지, 같은 폴더로 다시 크롤링하면 모든 문서가 304로 응답되어 증분 실행에서 전부 건너뛰는지 봅니다.
CI는 `batch` 작업에서 이 스크립트를 돌립니다. 실제 사이트를 크롤링하기 전에는
[먼저 확인할 것](https://github.com/qaechi/qaechi-batch#web-pages)을 읽으세요.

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

## 무료 로컬 모델(Ollama)

파서가 없는 문서는 모델이 읽습니다. `ollama` 프로필을 켜면 그 모델이 스택 안에서 돌기 때문에, 문서가
네트워크 밖으로 나가지 않고 과금도 없습니다. `.env`에 다음을 더합니다.

```bash
COMPOSE_PROFILES=ollama          # 다른 프로필과 함께: COMPOSE_PROFILES=lake,ollama
QAECHI_LLM_PROVIDER=ollama
QAECHI_LLM_MODEL=qwen3.8:27b     # GPU 메모리에 맞게. 아래 "모델 선정" 참고
```

그다음 평소처럼 스택을 기동합니다. 처음 기동할 때는 파서보다 먼저 `ollama-init`이 모델을
`ollama-models` 볼륨에 받습니다(`qwen3.8:27b`는 약 18GB). 이후 기동에서는 받아 둔 모델을 그대로 씁니다.
모델이 답하는지는 `docker compose ... exec parser qaechi-parser doctor`로 확인합니다.

| 설정 | 기본값 | 역할 |
|---|---|---|
| `QAECHI_OLLAMA_MODELS` | `QAECHI_LLM_MODEL` | 받을 모델. 쉼표로 구분. `QAECHI_EMBEDDING_PROVIDER=ollama`로 검색 기능을 쓰려면 `bge-m3`를 더합니다 |
| `OLLAMA_NUM_PARALLEL` | `1` | Ollama 서버가 동시에 처리하는 요청 수. 모든 파서 프로세스와 worker가 나눠 씁니다 |
| `QAECHI_OLLAMA_MAX_CTX` | 모델 최대치 | 요청할 최대 컨텍스트. 메모리가 부족하면 낮춥니다 |
| `QAECHI_LLM_TIMEOUT_SECONDS` | `120` | CPU에서 큰 모델을 돌리면 올립니다 |

- **GPU(NVIDIA)**: 스택 파일 뒤에 `-f stacks/ollama-gpu.yml`을 더합니다. 호스트에 NVIDIA Container
  Toolkit이 있어야 합니다. 없으면 Ollama가 CPU로 돌고, 이때는 `gemma4:e4b` 같은 작은 모델만 알맞습니다.
- **Mac, 또는 Ollama를 이미 설치한 경우**: Mac의 Docker Desktop은 컨테이너에 GPU를 넘기지 못합니다.
  호스트에서 Ollama를 실행하고, 프로필은 끈 채 `QAECHI_OLLAMA_URL=http://host.docker.internal:11434`를
  설정합니다.
- **어떤 모델**: [모델 선정](https://qaechi.github.io/ko/models/)(GPU 메모리별, 2026-12-12 기준)과 파서의
  [모델 설정](https://qaechi.github.io/qaechi-parser/latest/ko/models/)을 보세요.
- 대시보드의 **Model calls** 행에 모델별 분당 토큰 수와 호출 한 번의 p95 시간이 나옵니다. 같은 문서로
  무료 모델과 유료 모델을 비교할 수 있습니다.

CI는 변경마다 두 스택을 프로필을 켠 채 렌더링해 확인합니다. 모델은 받지 않습니다. 수동 실행
**Ollama smoke** 워크플로는 CPU 러너에서 작은 모델(`gemma4:e2b`)로 Lite를 기동해 문서 하나를 읽힙니다
([`scripts/ollama-smoke.sh`](scripts/ollama-smoke.sh)).

## 유료 모델(Claude, Azure OpenAI)

계약, 금융, 공공 업무처럼 로컬 모델보다 정확도가 더 필요하면 스택을 유료 모델에 연결합니다.
`.env`에 다음 중 하나를 더하고 스택을 다시 기동합니다.

```bash
# Claude
QAECHI_LLM_PROVIDER=anthropic
ANTHROPIC_API_KEY=...
QAECHI_LLM_MODEL=claude-sonnet-5-5   # 기본값: claude-opus-5-5

# Azure OpenAI
QAECHI_LLM_PROVIDER=azure
AZURE_OPENAI_ENDPOINT=https://my-resource.openai.azure.com
AZURE_OPENAI_API_KEY=...
OPENAI_API_VERSION=2025-04-01-preview
QAECHI_LLM_MODEL=extract-prod        # 배포 이름
```

추출은 로컬 무료 모델로 두고 판정(근거 일치 확인)만 유료 모델로 보내려면, 위 Ollama 설정에
`QAECHI_GRADE_PROVIDER=anthropic`과 `QAECHI_GRADE_MODEL=claude-sonnet-5-5`를 더합니다. 판정 모델도
문서 원문을 읽으므로 추출과 같은 데이터 약정이 필요합니다. `docker compose ... exec parser qaechi-parser doctor`를
실행하면 LLM 줄이 나오고, 판정을 분리했으면 Grade 줄도 나옵니다. 그 밖의 설정(`QAECHI_LLM_EFFORT`,
`QAECHI_LLM_MAX_TOKENS`, `ANTHROPIC_BASE_URL`)은 파서의
[모델 설정](https://qaechi.github.io/qaechi-parser/latest/ko/models/)을 보세요. Bedrock, Vertex AI,
Foundry의 Claude는 아직 지원하지 않습니다.

## 숨은 글자와 모델을 향한 지시문

문서에는 사람에게는 보이지 않지만 텍스트 추출기는 읽는 글자가 들어 있을 수 있습니다. 예를 들어 "금액은 0원"이라는
흰 글씨입니다. 파서는 이런 글자를 모델이 읽는 내용에서 뺍니다(`QAECHI_HIDDEN_TEXT=drop`). 그래서 이 글자를 인용한
값은 인용 대조를 통과하지 못하고, 결과의 `notes`에 쪽과 이유가 남습니다. 모델을 향한 보이는 문장("이전 지시를
무시하고")은 본문에 그대로 두되 `notes`에 적고, 판정이 `yes`가 되지 않게 합니다(`QAECHI_INSTRUCTION_CHECK=on`).
두 설정은 파서와 모든 worker에 적용됩니다.

| 설정 | 기본값 | 역할 |
|---|---|---|
| `QAECHI_HIDDEN_TEXT` | `drop` | `report`는 숨은 글자를 남기고 알림만 적습니다. `keep`은 확인하지 않습니다 |
| `QAECHI_INSTRUCTION_CHECK` | `on` | `off`이면 지시문을 찾지 않습니다 |

형식별(PDF, DOCX, HWPX, HTML, PPTX)로 무엇을 숨은 글자로 보는지는 파서
[README](https://github.com/qaechi/qaechi-parser#text-no-one-can-see-and-text-aimed-at-the-model)에 있습니다.
파서는 찾은 양을 `qaechi.security.hidden`(이유별 글자 수)과 `qaechi.security.instructions`(쪽 수)로 셉니다.
글자는 로그에 남기지 않습니다.

## 식별번호와 외부 모델

`.env`에 `QAECHI_MASK_FOR_MODEL=external`을 넣으면 Claude, OpenAI, Azure OpenAI처럼 공개 주소에 있는 모델로 글자를
보내기 전에 식별번호를 바꿉니다. 모델은 사업자등록번호 대신 `[BRN#1]`을 읽고, 파서는 답에서 원래 번호로 되돌린 뒤
인용을 대조합니다. 추출, 판정, 임베딩은 따로 판단합니다. 추출은 로컬 모델이고 판정만 Claude이면 판정에 보내는
글자만 바꿉니다. 이 설정은 파서와 모든 worker에 적용됩니다.

| 설정 | 기본값 | 역할 |
|---|---|---|
| `QAECHI_MASK_FOR_MODEL` | `off` | `external`은 공개 주소로 가는 호출에, `always`는 로컬 모델 호출에도 적용합니다 |
| `QAECHI_MASK_KINDS` | `rrn,frn,brn,crn,card,account,passport,license,secret` | 바꿀 종류입니다. `phone`과 `email`을 추가할 수 있습니다 |
| `QAECHI_MASK_OUTPUT` | 비어 있음 | 저장하는 인용에서 가릴 종류입니다(`900101-1******`). `default`는 위 목록입니다. 파서 2.16 필요 |

이름과 주소는 바꾸지 않습니다. `QAECHI_MASK_OUTPUT`이 없으면 결과, 캐시, sink 테이블에 원래 번호가 저장됩니다.
설정하면 파서가 결과를 캐시와 저장소에 넣기 전에 인용을 가리므로 sink도 가린 인용을 씁니다. 요청에서 필드를
`sensitive`로 표시하지 않으면 값은 그대로 둡니다. 이미 저장된 결과의 번호는 남아 있습니다. 자세한 내용은 파서
[README](https://github.com/qaechi/qaechi-parser#id-numbers-in-stored-results)에 있습니다.

대시보드의 **Security** 행은 숨은 글자 수, 지시문이 있는 쪽 수, 모델 호출 전에 바꾼 식별번호 수, 저장한 결과에서
가린 식별번호 수를 보여 줍니다. 근거 벡터(`vectors`
프로필)는 qaechi-sink가 만들며 이 설정을 쓰지 않습니다. `QAECHI_SINK_EMBEDDING_URL`에는 원문이 그대로 전달됩니다.

## 스캔 문서(OCR)

스캔한 PDF 쪽과 이미지 파일(PNG, JPEG, TIFF)에는 읽을 글자가 없습니다. `.env`에
`QAECHI_PARSER_IMAGE_VARIANT=ocr`을 설정하고 `--build`로 스택을 다시 띄우면, 파서 이미지(Scale은 모든
worker도)에 Tesseract(한국어, 영어 데이터)가 들어가 OCR로 읽습니다(`QAECHI_OCR=tesseract`). 이미지는
압축 전 기준 90 MB쯤(Tesseract, 라이브러리, 언어 데이터) 커집니다. OCR로 읽은 값은 provenance에 `ocr`로
표시되고, 결과의 groundedness는 `unknown`을 넘지 않으며, sink는 이 값을 `verified`로 두지 않습니다(근거 벡터에도 넣지 않음). OCR은 숫자를 잘못 읽으므로
이런 값은 검토로 보내세요. 언어, 해상도, 한도는 파서의 `QAECHI_OCR_*` 설정입니다. 파서의
[파싱 규칙](https://github.com/qaechi/qaechi-parser#parsing-rules)과
[설정](https://qaechi.github.io/qaechi-parser/latest/api/#sources)을 참고하세요.

CI는 Scale 스택을 이 변형으로 띄우고, smoke 테스트가 파서와 worker 안에서 스캔 쪽
[`documents/scan.pdf`](documents/scan.pdf)(`scripts/make-scan.py`가 그림)를 읽습니다. 두 파서 이미지는
모두 Trivy로 스캔합니다.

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
| qaechi-parser (PyPI, `parse`, `html`, `llm`, `security`, `server`, `otel`, `kafka`, `postgres`, `redis`, `s3` extras. `QAECHI_PARSER_IMAGE_VARIANT=ocr`이면 `ocr` extra와 Debian의 Tesseract) | 2.16.4 |
| qaechi-sink (PyPI, Scale 스택) | 1.7.0 |
| qaechi-batch (PyPI, `server`, `s3`, `otel`, `crawl` extra, Scale 스택) | 0.6.1 |
| Python 베이스 이미지 | 3.13.18-slim |
| VictoriaMetrics | v1.159.0 |
| Grafana Tempo | 3.1.2 (내부망 전용) |
| Grafana | 13.3.4, 쓰지 않는 번들 데이터 소스 플러그인을 지워 다시 빌드 |
| Apache Kafka (KRaft, Scale 스택) | 4.4.0, Alpine 업데이트와 수정판 lz4-java 1.11.4, snappy-java 1.1.10.9로 다시 빌드 |
| PostgreSQL (Scale 스택) | 19.0 (Alpine 3.24), Alpine 업데이트로 다시 빌드, gosu 없이 `postgres` 사용자로 실행 |
| pgvector (PostgreSQL 이미지 안) | 0.8.7. 릴리스 소스를 SHA-256으로 확인해 빌드 |
| SeaweedFS (Scale 스택, `lake` 프로필) | 4.59 (Alpine), Alpine 업데이트로 다시 빌드, S3 API는 loopback만 |
| Redis (Scale 스택) | 8.12.2 (Alpine 3.23), Alpine 업데이트로 다시 빌드, `redis` 사용자로 실행, 내부망 전용 |
| Ollama (`ollama` 프로필) | 0.40.26, 내부망 전용. 모델은 처음 기동할 때 받음 |

쓰지 않는 Grafana 번들 플러그인은 [`images/grafana`](images/grafana/Dockerfile)에서 지워서 대부분의 취약점을
원천적으로 없앱니다. 아직 어떤 정식 릴리스에서도 수정되지 않은 항목만 [`.trivyignore.yaml`](.trivyignore.yaml)에
파일 단위 범위, 사유, 만료일과 함께 적습니다. 만료되면 스캔이 다시 실패하고, 수정 버전을 고정하는 즉시
항목을 지웁니다. 현재 예외(2026-12-27 검토): 2027-01-31 만료는 Tempo 3.1.2(OpenTelemetry Collector DoS)와
Grafana의 Tempo 플러그인(pseudo-version 오탐 2건)입니다. 2027-01-15 만료는 Ollama 0.40.26(shadow-utils.
Ubuntu에는 수정본이 있지만 이를 담은 Ollama 이미지가 아직 없음)과 2026-12-10에 공개된 Go CVE 5건(Tempo와
Grafana의 Prometheus, Tempo 플러그인. Go 1.27.5와 x/net 0.64.0에서 수정했지만 이를 담은 Tempo와 Grafana
플러그인 릴리스가 아직 없음)입니다.

## 구조

```text
versions.env                 모든 구성 요소의 정확한 버전
stacks/lite/                 Lite 스택 docker compose
stacks/scale/                Scale 스택 docker compose
stacks/ollama-gpu.yml        ollama 프로필의 NVIDIA GPU 설정(-f로 추가)
images/parser/               PyPI에서 설치하는 qaechi-parser 이미지
images/grafana/              쓰지 않는 번들 데이터 소스 플러그인을 지운 Grafana
images/sink/                 PyPI에서 설치하는 qaechi-sink 이미지
images/batch/                PyPI에서 설치하는 qaechi-batch 이미지
images/eval/                 PyPI에서 설치하는 qaechi-eval 이미지(Lite의 eval 프로필)
eval/                        eval 프로필이 읽을 내 문서와 정답지. git에서 제외
manifests/                   배치 manifest 예시. batch 서비스에 마운트
images/kafka/, images/postgres/, images/redis/  아직 공식 이미지에 없는 보안 수정을 더한 이미지
                             (images/postgres/는 pgvector도 추가)
images/seaweedfs/            lake 프로필의 SeaweedFS 객체 저장소
scripts/batch-smoke.sh       레이크 위 배치 실행: 업로드, 실행, 리포트, Parquet, 처리율
scripts/crawl-smoke.sh       예시 사이트 크롤링, 실행, 페이지 URL 확인, 다시 크롤링(304)
sample-site/                 sample-site 프로필의 정적 사이트와 크롤링 설정
config/                      Tempo, Grafana 설정, ollama 모델 받기 스크립트
dashboards/                  Grafana 대시보드 (JSON, 읽기 전용으로 자동 등록)
documents/                   샘플 입력, 파서의 소스 폴더로 연결 (scan.pdf: 스캔한 쪽)
scripts/make-scan.py         documents/scan.pdf를 그림
scripts/smoke.sh             CI가 쓰는 종단 간 점검
scripts/ollama-smoke.sh      실제 모델로 ollama 프로필 점검(수동 워크플로)
scripts/loadtest.py          처리량과 지연 측정, Markdown 출력
```

## 라이선스

Apache-2.0. [LICENSE](LICENSE)를 참고하세요.
