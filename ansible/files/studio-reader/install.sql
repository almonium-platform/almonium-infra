-- Run once per Studio database after Django has created the catalogue tables.
-- No password, no PgBouncer mapping. Use the container's existing local socket.
BEGIN;
SET LOCAL lock_timeout = '4s';
SET LOCAL search_path = pg_catalog;
DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'studio_reader') THEN
        CREATE ROLE studio_reader LOGIN;
    END IF;
    IF EXISTS (SELECT FROM pg_auth_members WHERE member = 'studio_reader'::regrole) THEN
        RAISE EXCEPTION 'studio_reader must not inherit or assume other roles';
    END IF;
END $$;
ALTER ROLE studio_reader LOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT
    NOREPLICATION NOBYPASSRLS CONNECTION LIMIT 3 PASSWORD NULL;
ALTER ROLE studio_reader SET default_transaction_read_only = on;
ALTER ROLE studio_reader SET statement_timeout = '15s';
ALTER ROLE studio_reader SET search_path = pg_catalog, studio_diagnostics;
GRANT CONNECT ON DATABASE almonium_studio TO studio_reader;

-- The application owns these views. Never grant the reader its table privileges.
SET LOCAL ROLE almonium_studio_prod;
CREATE SCHEMA IF NOT EXISTS studio_diagnostics;
REVOKE ALL ON SCHEMA studio_diagnostics FROM PUBLIC;
CREATE OR REPLACE VIEW studio_diagnostics.summary_runs WITH (security_barrier = true) AS
SELECT r.id, e.id AS edition_id, e.slug AS edition, r.status, r.error, r.summary, r.processor_version,
       r.created_at, r.started_at, r.finished_at, r.updated_at
FROM public.catalog_pipelinerun r
JOIN public.catalog_edition e ON e.id = r.edition_id
JOIN public.catalog_work w ON w.id = e.work_id
WHERE r.stage = 'book_summary' AND e.edition_type = 'original'
  AND e.status = 'published' AND e.withdrawal_requested_at IS NULL
  AND w.visibility = 'public' AND w.owner_id IS NULL;

CREATE OR REPLACE VIEW studio_diagnostics.summary_calls WITH (security_barrier = true) AS
SELECT r.id AS run_id, r.edition, a.status, a.started_at, a.finished_at,
       a.input_tokens, a.output_tokens, a.estimated_cost_usd,
       a.response_payload ->> 'text' AS answer
FROM studio_diagnostics.summary_runs r
JOIN public.catalog_airun a ON a.pipeline_run_id = r.id AND a.edition_id = r.edition_id;

GRANT USAGE ON SCHEMA studio_diagnostics TO studio_reader;
GRANT SELECT ON studio_diagnostics.summary_runs, studio_diagnostics.summary_calls TO studio_reader;
RESET ROLE;
DO $$
BEGIN
    IF has_database_privilege('studio_reader', current_database(), 'CREATE,TEMP')
       OR has_schema_privilege('studio_reader','public','CREATE')
       OR has_schema_privilege('studio_reader','studio_diagnostics','CREATE')
       OR EXISTS (
          SELECT FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
          WHERE n.nspname IN ('public','studio_diagnostics') AND c.relkind IN ('r','v','p','m','f')
            AND (has_any_column_privilege('studio_reader',c.oid,'INSERT,UPDATE,REFERENCES')
              OR has_table_privilege('studio_reader',c.oid,'DELETE,TRUNCATE,TRIGGER')
              OR (n.nspname = 'public' AND has_any_column_privilege('studio_reader',c.oid,'SELECT')))
       ) THEN
        RAISE EXCEPTION 'unexpected Studio reader privileges';
    END IF;
END $$;
COMMIT;
