# qaechi-sink from PyPI: result events into PostgreSQL (with pgvector evidence vectors), MySQL,
# MongoDB, a webhook or Parquet (S3, folder), with OpenTelemetry metrics.
ARG PYTHON_IMAGE=python:3.13.18-slim
FROM ${PYTHON_IMAGE}
ARG QAECHI_SINK_VERSION
# Debian security updates first; installers are removed at the end (nothing installs at runtime).
RUN test -n "$QAECHI_SINK_VERSION" \
 && apt-get update && apt-get upgrade -y --no-install-recommends \
 && rm -rf /var/lib/apt/lists/* \
 && pip install --no-cache-dir --upgrade pip \
 && pip install --no-cache-dir "qaechi-sink[kafka,postgres,mysql,mongodb,parquet,vectors,otel]==${QAECHI_SINK_VERSION}" \
 && python -m pip uninstall -y setuptools wheel pip \
 && useradd --create-home --uid 10001 qaechi
USER qaechi
WORKDIR /home/qaechi
CMD ["qaechi-sink", "run"]
