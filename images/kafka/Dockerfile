# Apache Kafka with security fixes the official image does not have yet:
#  - Alpine package updates (apk upgrade)
#  - compression libraries replaced by their patched releases from Maven Central, checked by SHA-256
# Remove a replacement as soon as a Kafka release ships that version (see versions.env).
#
# Stages: `kafka` (the broker and its tools, the default) and `connect` (the same image with the
# Debezium PostgreSQL connector for the enterprise profile's outbox relay).
ARG KAFKA_IMAGE
FROM ${KAFKA_IMAGE} AS kafka

USER root
ARG LZ4_VERSION=1.11.4
ARG LZ4_SHA256=58c8e0b813960d2a248e050c353baea73139b48a2ffc55382d42c69707e17325
ARG SNAPPY_VERSION=1.1.10.9
ARG SNAPPY_SHA256=35228628442e4b9797681c7cbd3b26594f6da3379159dbd0cb07094ed3aece0d
RUN set -eu; \
    apk upgrade --no-cache; \
    cd /opt/kafka/libs; \
    m=https://repo1.maven.org/maven2; \
    replace() { old="$1"; url="$2"; sha="$3"; new="$(basename "$url")"; \
      ls $old >/dev/null; rm -f $old; \
      wget -q -O "$new" "$url"; \
      echo "$sha  $new" | sha256sum -c -; \
      chmod 644 "$new"; }; \
    replace 'lz4-java-1.*.jar' "$m/at/yawk/lz4/lz4-java/$LZ4_VERSION/lz4-java-$LZ4_VERSION.jar" "$LZ4_SHA256"; \
    replace 'snappy-java-1.*.jar' "$m/org/xerial/snappy/snappy-java/$SNAPPY_VERSION/snappy-java-$SNAPPY_VERSION.jar" "$SNAPPY_SHA256"; \
    ls lz4-java-* snappy-java-*
USER appuser

# Kafka Connect with only the Debezium PostgreSQL connector plugin (connector, outbox EventRouter
# and the PostgreSQL JDBC driver: a dozen jars), from Maven Central, checked by SHA-256. curl
# registers the connector through Connect's REST API (config/debezium/start-connect.sh).
FROM kafka AS connect
USER root
ARG DEBEZIUM_VERSION
ARG DEBEZIUM_POSTGRES_PLUGIN_SHA256
RUN set -eu; \
    test -n "$DEBEZIUM_VERSION" && test -n "$DEBEZIUM_POSTGRES_PLUGIN_SHA256"; \
    apk add --no-cache curl; \
    mkdir -p /opt/connect-plugins; \
    cd /tmp; \
    wget -q -O plugin.tar.gz "https://repo1.maven.org/maven2/io/debezium/debezium-connector-postgres/$DEBEZIUM_VERSION/debezium-connector-postgres-$DEBEZIUM_VERSION-plugin.tar.gz"; \
    echo "$DEBEZIUM_POSTGRES_PLUGIN_SHA256  plugin.tar.gz" | sha256sum -c -; \
    tar xzf plugin.tar.gz -C /opt/connect-plugins; \
    rm plugin.tar.gz; \
    chmod -R a+rX /opt/connect-plugins; \
    ls /opt/connect-plugins/debezium-connector-postgres/*.jar
USER appuser

FROM kafka
