# VictoriaMetrics with Alpine security updates. The upstream image is Alpine-based and is
# republished only with new VictoriaMetrics releases, so fixed busybox/OpenSSL CVEs are applied
# here. wget (busybox) stays: the compose health check and scripts/smoke.sh use it.
ARG VICTORIAMETRICS_IMAGE
FROM ${VICTORIAMETRICS_IMAGE}

RUN apk upgrade --no-cache
