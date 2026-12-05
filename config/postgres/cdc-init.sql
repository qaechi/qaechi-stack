-- Prepares PostgreSQL for the outbox relay (Scale stack, profile enterprise). Run by cdc-init on
-- every start; every statement can run again. For your own database, run the same as its owner:
--   psql -v cdc_password=... -f cdc-init.sql
-- The server needs wal_level=logical (set on the postgres service).

-- The outbox table, as qaechi-outbox (Java and Python) defines it. Your migrations may create it
-- first; then this changes nothing.
CREATE TABLE IF NOT EXISTS qaechi_outbox (
  id            uuid         PRIMARY KEY,
  aggregatetype varchar(64)  NOT NULL,
  aggregateid   varchar(200) NOT NULL,
  type          varchar(64)  NOT NULL,
  payload       jsonb        NOT NULL,
  traceparent   varchar(55),
  created_at    timestamptz  NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS qaechi_outbox_created_at ON qaechi_outbox (created_at);

-- The relay's own user: it may replicate and read the outbox table, nothing else.
SELECT 'CREATE ROLE qaechi_cdc' WHERE NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'qaechi_cdc')
\gexec
ALTER ROLE qaechi_cdc WITH LOGIN REPLICATION PASSWORD :'cdc_password';
GRANT USAGE ON SCHEMA public TO qaechi_cdc;
GRANT SELECT ON qaechi_outbox TO qaechi_cdc;

-- Changes of the outbox table only go to the relay, not those of any other table.
SELECT 'CREATE PUBLICATION qaechi_outbox_pub FOR TABLE qaechi_outbox'
WHERE NOT EXISTS (SELECT FROM pg_publication WHERE pubname = 'qaechi_outbox_pub')
\gexec
