# qaechi-eval from PyPI with the parser version of this stack, so its numbers are those of the
# parser service next to it. No server, queue or telemetry extras: it runs one command and exits.
# QAECHI_PARSER_IMAGE_VARIANT=ocr adds Tesseract, as in images/parser.
ARG PYTHON_IMAGE=python:3.13.18-slim
FROM ${PYTHON_IMAGE}
ARG QAECHI_EVAL_VERSION
ARG QAECHI_PARSER_VERSION
ARG QAECHI_PARSER_IMAGE_VARIANT=
# Debian security updates first; installers are removed at the end (nothing installs at runtime).
RUN test -n "$QAECHI_EVAL_VERSION" && test -n "$QAECHI_PARSER_VERSION" \
 && extras=parse,html,llm,security \
 && case "$QAECHI_PARSER_IMAGE_VARIANT" in "") ;; ocr) extras="$extras,ocr" ;; \
      *) echo "unknown QAECHI_PARSER_IMAGE_VARIANT=$QAECHI_PARSER_IMAGE_VARIANT (use ocr or leave it empty)"; exit 1 ;; esac \
 && apt-get update && apt-get upgrade -y --no-install-recommends \
 && if [ "$QAECHI_PARSER_IMAGE_VARIANT" = ocr ]; then apt-get install -y --no-install-recommends \
      tesseract-ocr tesseract-ocr-kor tesseract-ocr-eng; fi \
 && rm -rf /var/lib/apt/lists/* \
 && pip install --no-cache-dir --upgrade pip \
 && pip install --no-cache-dir "qaechi-eval==${QAECHI_EVAL_VERSION}" \
      "qaechi-parser[${extras}]==${QAECHI_PARSER_VERSION}" \
 && python -m pip uninstall -y setuptools wheel pip \
 && useradd --create-home --uid 10001 qaechi
USER qaechi
ENV QAECHI_OCR=${QAECHI_PARSER_IMAGE_VARIANT:+tesseract}
WORKDIR /eval
ENTRYPOINT ["qaechi-eval"]
CMD ["--help"]
