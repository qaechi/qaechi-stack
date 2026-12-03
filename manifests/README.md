# Manifests

Mounted read-only into the `batch` service of the Scale stack at `/manifests`. Each `.jsonl` line
is one document (`documentId`, `source` relative to `documents/`, optional `docType`, `etag`).
Submit one with `qaechi-batch submit /manifests/<file>` or `POST http://127.0.0.1:3200/runs`.
`smoke.jsonl` is used by `scripts/smoke.sh scale`: five copies of the ledger and one missing file.
