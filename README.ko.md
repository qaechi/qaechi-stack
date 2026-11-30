# qaechi-stack

**[qaechi-parser](https://github.com/qaechi/qaechi-parser)**를 바로 띄울 수 있는 스택 모음입니다.
파서, 지표, trace, Grafana 대시보드가 함께 연결되어 있습니다. 처리량에 맞는 스택을 고르세요.

[English](README.md) | [문서](https://qaechi.github.io/qaechi-parser/latest/observability/)

| 스택 | 대상 | 상태 |
|---|---|---|
| **Lite** | 파서 서비스 1개 + 전체 관측성. PoC, 작은 팀, 하루 수천 건 이하 | **사용 가능** |
| **Scale** | Kafka, 파서 worker 여러 개, Postgres, S3. 상시 대용량 | 예정 |
| **Batch** | 매니페스트 분할, 진행률 집계, Parquet·pgvector 출력 | 예정 |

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

Grafana(<http://127.0.0.1:3000>, 사용자 `admin`)를 열면 **Qaechi: parser overview** 대시보드가 홈으로
나옵니다.

| 영역 | 보여 주는 것 |
|---|---|
| 처리량 | 기간 내 작업 수, 성공률, p95, 토큰 0개 작업 비율(파서 경로), 분당 작업 수 |
| 지연 | 작업 p50·p95, 단계별 p95(fetch, load, chunk, extract, grade, save) |
| 근거 품질 | 인용이 확인된 값의 비율, `null` 값, 원문에 없는 인용, 근거가 확인된 결과 비율 |
| Trace | Tempo의 최근 작업. 하나를 열면 모든 단계가 span으로 보임 |

문서는 `documents/`에 넣으세요. 파서의 소스 폴더로 읽기 전용 연결됩니다. API 호출은
[샘플](https://github.com/qaechi/qaechi-examples/blob/main/README.ko.md)과 같습니다. 외부에는 loopback으로만
열리고, VictoriaMetrics와 Tempo는 내부망에만 있습니다.

## 버전과 보안

모든 구성 요소는 [`versions.env`](versions.env)에 정확한 버전으로 고정합니다. 갱신 시점의 최신 안정 버전을
쓰고, OSV 취약점 DB로 확인합니다. CI는 변경마다 스택을 실제로 띄워 smoke 테스트를 돌리고,
**모든 이미지를 Trivy로 스캔해 수정 가능한 HIGH·CRITICAL 취약점이 있으면 실패**합니다. 매주 정기 실행으로
새로 공개된 취약점도 잡습니다.

| 구성 요소 | 버전 |
|---|---|
| qaechi-parser (PyPI, `parse`, `server`, `otel` extras) | 2.1.0 |
| Python 베이스 이미지 | 3.13.18-slim |
| VictoriaMetrics | v1.157.0 |
| Grafana Tempo | 3.1.1 (내부망 전용) |
| Grafana | 13.3.2, Prometheus와 Tempo 데이터 소스 플러그인만 남겨 다시 빌드 |

쓰지 않는 Grafana 번들 플러그인은 [`images/grafana`](images/grafana/Dockerfile)에서 지워서 대부분의 취약점을
원천적으로 없앱니다. 아직 어떤 정식 릴리스에서도 수정되지 않은 항목만 [`.trivyignore.yaml`](.trivyignore.yaml)에
파일 단위 범위, 사유, 만료일과 함께 적습니다. 만료되면 스캔이 다시 실패하고, 수정 버전을 고정하는 즉시
항목을 지웁니다. 현재 예외(2026-11-30 검토, 2026-12-31 만료): Tempo 3.1.1(go-jose, x/net DoS),
Grafana의 Tempo 플러그인(x/net DoS, pseudo-version 오탐 2건).

## 구조

```text
versions.env                 모든 구성 요소의 정확한 버전
stacks/lite/                 Lite 스택 docker compose
images/parser/               PyPI에서 설치하는 qaechi-parser 이미지
images/grafana/              스택이 쓰는 플러그인만 남긴 Grafana
config/                      Tempo, Grafana 설정
dashboards/                  Grafana 대시보드 (JSON, 읽기 전용으로 자동 등록)
documents/                   샘플 입력, 파서의 소스 폴더로 연결
scripts/smoke.sh             CI가 쓰는 종단 간 점검
```

## 라이선스

Apache-2.0. [LICENSE](LICENSE)를 참고하세요.
