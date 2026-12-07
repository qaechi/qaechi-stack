# qaechi-parser service from PyPI, with the HTTP server, OpenTelemetry, Kafka, PostgreSQL, Redis
# and S3 extras, and `html` for better main-content detection in web pages.
ARG PYTHON_IMAGE=python:3.13.18-slim
FROM ${PYTHON_IMAGE}
ARG QAECHI_PARSER_VERSION
# Debian security updates first: the base image can lag behind them by days.
# Installers are removed at the end: the service never installs anything at runtime, and pip
# vendors an old copy of setuptools' pkg_resources that scanners report.
RUN test -n "$QAECHI_PARSER_VERSION" \
 && apt-get update && apt-get upgrade -y --no-install-recommends \
 && rm -rf /var/lib/apt/lists/* \
 && pip install --no-cache-dir --upgrade pip \
 && pip install --no-cache-dir "qaechi-parser[parse,html,server,otel,kafka,postgres,redis,s3]==${QAECHI_PARSER_VERSION}" \
 && python -m pip uninstall -y setuptools wheel pip \
 && useradd --create-home --uid 10001 qaechi
USER qaechi
WORKDIR /home/qaechi
EXPOSE 3100
HEALTHCHECK --interval=10s --timeout=3s --retries=12 \
  CMD python -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:3100/health')"
# 0.0.0.0 inside the container only; compose publishes it on loopback.
CMD ["qaechi-parser", "serve", "--host", "0.0.0.0", "--port", "3100"]
