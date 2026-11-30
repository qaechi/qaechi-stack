# Grafana with only the data source plugins this stack uses (Prometheus for VictoriaMetrics, Tempo).
# The other bundled plugins are removed: they are never loaded here, and several ship Go
# dependencies with known vulnerabilities, so removing them shrinks the attack surface.
ARG GRAFANA_IMAGE
FROM ${GRAFANA_IMAGE}

USER root
RUN set -eu; cd /usr/share/grafana/data/plugins-bundled; \
    for p in *; do \
      case "$p" in prometheus|tempo) ;; *) rm -rf "$p" ;; esac; \
    done; \
    test -d prometheus && test -d tempo; ls
USER 472
