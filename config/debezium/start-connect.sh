#!/bin/sh
# Starts the Kafka Connect worker of the outbox relay (service cdc-relay) and registers the
# qaechi-outbox connector (config/debezium/qaechi-outbox.json) through the REST API. PUT replaces
# the configuration, so a changed file takes effect on the next start; the position in the WAL is
# kept in qaechi.cdc.offsets either way.
set -eu
[ -n "${QAECHI_CDC_PASSWORD:-}" ] || { echo "set QAECHI_CDC_PASSWORD in .env" >&2; exit 1; }

/opt/kafka/bin/connect-distributed.sh /etc/qaechi/connect-distributed.properties &
worker=$!
trap 'kill -TERM "$worker" 2>/dev/null; wait "$worker"' TERM INT

until curl -fsS -o /dev/null http://127.0.0.1:8083/connectors; do
  kill -0 "$worker" 2>/dev/null || { echo "Kafka Connect stopped before it was ready" >&2; exit 1; }
  sleep 2
done
curl -fsS -X PUT -H "Content-Type: application/json" --data @/etc/qaechi/qaechi-outbox.json \
  http://127.0.0.1:8083/connectors/qaechi-outbox/config > /dev/null
echo "connector qaechi-outbox registered"
wait "$worker"
