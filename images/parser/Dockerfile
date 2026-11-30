# qaechi-parser service from PyPI, with the HTTP server and OpenTelemetry extras.
ARG PYTHON_IMAGE=python:3.13.18-slim
FROM ${PYTHON_IMAGE}
ARG QAECHI_PARSER_VERSION
RUN test -n "$QAECHI_PARSER_VERSION" \
 && pip install --no-cache-dir --upgrade pip \
 && pip install --no-cache-dir "qaechi-parser[parse,server,otel]==${QAECHI_PARSER_VERSION}" \
 && useradd --create-home --uid 10001 qaechi
USER qaechi
WORKDIR /home/qaechi
EXPOSE 3100
HEALTHCHECK --interval=10s --timeout=3s --retries=12 \
  CMD python -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:3100/health')"
# 0.0.0.0 inside the container only; compose publishes it on loopback.
CMD ["qaechi-parser", "serve", "--host", "0.0.0.0", "--port", "3100"]
