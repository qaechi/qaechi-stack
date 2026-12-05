#!/bin/sh
# Health of cdc-relay: the qaechi-outbox connector and its task are both RUNNING.
n=$(curl -fsS http://127.0.0.1:8083/connectors/qaechi-outbox/status | grep -o '"state":"RUNNING"' | wc -l)
[ "$n" -eq 2 ]
