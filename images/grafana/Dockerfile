# Grafana without the bundled data source plugins this stack never uses.
# Each one listed here is a separate Go binary, and several ship dependencies with known
# vulnerabilities, so removing them shrinks the attack surface. Panels and the Prometheus and Tempo
# data sources stay (Grafana 13 loads some core plugins from this folder, so this is a denylist).
# Alpine security updates are applied on top, so fixed busybox/OpenSSL CVEs do not wait for upstream.
ARG GRAFANA_IMAGE
FROM ${GRAFANA_IMAGE}

USER root
RUN set -eu; \
    apk upgrade --no-cache; \
    cd /usr/share/grafana/data/plugins-bundled; \
    for p in cloudwatch elasticsearch grafana-postgresql-datasource grafana-pyroscope-datasource \
             influxdb jaeger loki mssql mysql opentsdb stackdriver zipkin; do \
      rm -rf "$p"; \
    done; \
    test -d prometheus && test -d tempo; ls
USER 472
