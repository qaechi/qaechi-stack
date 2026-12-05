#!/bin/sh
# Sends the outbox replication slot's state to VictoriaMetrics every 15 s (Scale stack, profile
# enterprise). A slot holds back WAL until the relay confirms it, so a stopped or slow relay
# fills the disk: qaechi_outbox_slot_lag_bytes is that held-back WAL, and the Grafana alert
# "Outbox relay lag" fires when it grows.
#   qaechi_outbox_slot_lag_bytes   WAL written since the relay's last confirmed position
#   qaechi_outbox_slot_active      1 while the relay is connected to the slot
#   qaechi_outbox_slot_present     1 once the relay has created the slot
set -u
SLOT=${QAECHI_CDC_SLOT:-qaechi_outbox}
URL=${VICTORIAMETRICS_URL:-http://victoriametrics:8428}/api/v1/import/prometheus
while :; do
  row=$(psql -XtA -F ' ' -v ON_ERROR_STOP=1 -c "
    select coalesce(max(active::int), 0), count(*),
           coalesce(max(pg_wal_lsn_diff(pg_current_wal_lsn(), confirmed_flush_lsn)), 0)::bigint
    from pg_replication_slots where slot_name = '$SLOT'" 2>/dev/null)
  if [ -n "$row" ]; then
    set -- $row
    printf 'qaechi_outbox_slot_active{slot="%s"} %s\nqaechi_outbox_slot_present{slot="%s"} %s\nqaechi_outbox_slot_lag_bytes{slot="%s"} %s\n' \
      "$SLOT" "$1" "$SLOT" "$2" "$SLOT" "$3" \
      | wget -q -O /dev/null --post-file=/dev/stdin "$URL" || echo "slot-lag: VictoriaMetrics not reachable" >&2
  else
    echo "slot-lag: PostgreSQL not reachable" >&2
  fi
  sleep 15
done
