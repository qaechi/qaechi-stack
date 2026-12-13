# Apache Kafka with security fixes the official image does not have yet:
#  - Alpine package updates (apk upgrade)
#  - compression libraries replaced by their patched releases from Maven Central, checked by SHA-256
# Remove a replacement as soon as a Kafka release ships that version (see versions.env).
ARG KAFKA_IMAGE
FROM ${KAFKA_IMAGE}

USER root
ARG LZ4_VERSION=1.11.4
ARG LZ4_SHA256=58c8e0b813960d2a248e050c353baea73139b48a2ffc55382d42c69707e17325
ARG SNAPPY_VERSION=1.1.10.9
ARG SNAPPY_SHA256=35228628442e4b9797681c7cbd3b26594f6da3379159dbd0cb07094ed3aece0d
# Maven Central answers 429 when many CI jobs fetch at once, so each download is retried with a
# growing wait (15, 30, 45, 60 s) before the build fails.
RUN set -eu; \
    apk upgrade --no-cache; \
    cd /opt/kafka/libs; \
    m=https://repo1.maven.org/maven2; \
    replace() { old="$1"; url="$2"; sha="$3"; new="$(basename "$url")"; \
      ls $old >/dev/null; rm -f $old; \
      for i in 1 2 3 4 5; do \
        if wget -q -O "$new" "$url"; then break; fi; \
        if [ "$i" = 5 ]; then echo "download failed: $url" >&2; exit 1; fi; \
        sleep $((i * 15)); \
      done; \
      echo "$sha  $new" | sha256sum -c -; \
      chmod 644 "$new"; }; \
    replace 'lz4-java-1.*.jar' "$m/at/yawk/lz4/lz4-java/$LZ4_VERSION/lz4-java-$LZ4_VERSION.jar" "$LZ4_SHA256"; \
    replace 'snappy-java-1.*.jar' "$m/org/xerial/snappy/snappy-java/$SNAPPY_VERSION/snappy-java-$SNAPPY_VERSION.jar" "$SNAPPY_SHA256"; \
    ls lz4-java-* snappy-java-*
USER appuser
