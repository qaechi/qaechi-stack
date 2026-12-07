# qaechi-batch coordinator from PyPI: runs over whole archives, published to the same Kafka job
# topic as the parser API, with retries, timeouts, reports and OpenTelemetry metrics, and `crawl`
# (sitemaps, WARC import) to turn web pages into a manifest.
ARG PYTHON_IMAGE=python:3.13.18-slim
FROM ${PYTHON_IMAGE}
ARG QAECHI_BATCH_VERSION
# Debian security updates first; installers are removed at the end (nothing installs at runtime).
# The reports folder is created here so a named volume mounted on it belongs to the service user.
RUN test -n "$QAECHI_BATCH_VERSION" \
 && apt-get update && apt-get upgrade -y --no-install-recommends \
 && rm -rf /var/lib/apt/lists/* \
 && pip install --no-cache-dir --upgrade pip \
 && pip install --no-cache-dir "qaechi-batch[server,s3,otel,crawl]==${QAECHI_BATCH_VERSION}" \
 && python -m pip uninstall -y setuptools wheel pip \
 && useradd --create-home --uid 10001 qaechi \
 && mkdir /home/qaechi/reports && chown qaechi:qaechi /home/qaechi/reports
USER qaechi
WORKDIR /home/qaechi
EXPOSE 3200
HEALTHCHECK --interval=10s --timeout=3s --retries=12 \
  CMD python -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:3200/health')"
# 0.0.0.0 inside the container only; compose publishes it on loopback.
CMD ["qaechi-batch", "serve", "--host", "0.0.0.0", "--port", "3200"]
