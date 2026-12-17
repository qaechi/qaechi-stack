# qaechi-parser service from PyPI, with the HTTP server, OpenTelemetry, Kafka, PostgreSQL, Redis
# and S3 extras, `html` for better main-content detection in web pages, and `llm` (LangChain,
# LangGraph, the Anthropic SDK) so documents without a parser reach a model: an OpenAI-compatible
# API, Claude or Azure OpenAI (QAECHI_LLM_PROVIDER). Ollama needs only httpx, which `parse` brings.
# `security` replaces ID numbers before a model call (QAECHI_MASK_FOR_MODEL).
# QAECHI_PARSER_IMAGE_VARIANT=ocr adds Tesseract with Korean and English data and the `ocr`
# extra, and turns OCR on (QAECHI_OCR=tesseract) for scanned PDF pages and image files. Empty:
# no OCR, a smaller image with fewer packages to scan.
ARG PYTHON_IMAGE=python:3.13.18-slim
FROM ${PYTHON_IMAGE}
ARG QAECHI_PARSER_VERSION
ARG QAECHI_PARSER_IMAGE_VARIANT=
# Debian security updates first: the base image can lag behind them by days.
# Installers are removed at the end: the service never installs anything at runtime, and pip
# vendors an old copy of setuptools' pkg_resources that scanners report.
RUN test -n "$QAECHI_PARSER_VERSION" \
 && extras=parse,html,llm,security,server,otel,kafka,postgres,redis,s3 \
 && case "$QAECHI_PARSER_IMAGE_VARIANT" in "") ;; ocr) extras="$extras,ocr" ;; \
      *) echo "unknown QAECHI_PARSER_IMAGE_VARIANT=$QAECHI_PARSER_IMAGE_VARIANT (use ocr or leave it empty)"; exit 1 ;; esac \
 && apt-get update && apt-get upgrade -y --no-install-recommends \
 && if [ "$QAECHI_PARSER_IMAGE_VARIANT" = ocr ]; then apt-get install -y --no-install-recommends \
      tesseract-ocr tesseract-ocr-kor tesseract-ocr-eng; fi \
 && rm -rf /var/lib/apt/lists/* \
 && pip install --no-cache-dir --upgrade pip \
 && pip install --no-cache-dir "qaechi-parser[${extras}]==${QAECHI_PARSER_VERSION}" \
 && python -m pip uninstall -y setuptools wheel pip \
 && useradd --create-home --uid 10001 qaechi
USER qaechi
# Empty (OCR off) in the default image, tesseract in the ocr variant.
ENV QAECHI_OCR=${QAECHI_PARSER_IMAGE_VARIANT:+tesseract}
WORKDIR /home/qaechi
EXPOSE 3100
HEALTHCHECK --interval=10s --timeout=3s --retries=12 \
  CMD python -c "import urllib.request; urllib.request.urlopen('http://127.0.0.1:3100/health')"
# 0.0.0.0 inside the container only; compose publishes it on loopback.
CMD ["qaechi-parser", "serve", "--host", "0.0.0.0", "--port", "3100"]
