#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
container=$(docker run --rm -d --network none -e POSTGRES_HOST_AUTH_METHOD=trust postgres:16)
trap 'docker rm -f "$container" >/dev/null' EXIT
for attempt in {1..45}; do
    if docker exec "$container" pg_isready -h 127.0.0.1 -U postgres >/dev/null; then break; fi
    sleep 1
done
query() {
    docker exec -i "$container" psql -XwAt -v ON_ERROR_STOP=1 -U "$1" -d "${2:-almonium_studio}"
}
query postgres postgres <<'SQL'
CREATE ROLE almonium_studio_prod LOGIN;
CREATE DATABASE almonium_studio OWNER almonium_studio_prod;
REVOKE CONNECT, TEMP ON DATABASE almonium_studio FROM PUBLIC;
SQL
query almonium_studio_prod <<'SQL'
CREATE TABLE catalog_work(id int, visibility text, owner_id int);
CREATE TABLE catalog_edition(id int, work_id int, slug text, edition_type text, status text,
                             withdrawal_requested_at timestamp);
CREATE TABLE catalog_pipelinerun(id int, edition_id int, stage text, status text, error text,
    summary jsonb, processor_version text, created_at timestamp, started_at timestamp,
    finished_at timestamp, updated_at timestamp);
CREATE TABLE catalog_airun(pipeline_run_id int, edition_id int, status text, started_at timestamp,
    finished_at timestamp, input_tokens int, output_tokens int, estimated_cost_usd numeric,
    response_payload jsonb);
CREATE TABLE auth_user(id int);
INSERT INTO catalog_work VALUES (1,'public',NULL),(2,'private',NULL),(3,'public',4);
INSERT INTO catalog_edition VALUES
    (1,1,'visible','original','published',NULL),(2,2,'upload','original','published',NULL),
    (3,3,'owned','original','published',NULL),(4,1,'draft','original','draft',NULL),
    (5,1,'withdrawn','original','published',now()),(6,1,'other','adaptation','published',NULL);
INSERT INTO catalog_pipelinerun (id,edition_id,stage)
    SELECT id,id,'book_summary' FROM catalog_edition;
INSERT INTO catalog_pipelinerun (id,edition_id,stage) VALUES (7,1,'publish');
INSERT INTO catalog_airun(pipeline_run_id,edition_id,response_payload)
    SELECT id,edition_id,jsonb_build_object('text',id) FROM catalog_pipelinerun;
INSERT INTO catalog_airun(pipeline_run_id,edition_id,response_payload) VALUES (1,2,'{"text":"private"}');
SQL
query postgres < install.sql
query postgres < install.sql
test "$(query studio_reader <<< 'SHOW transaction_read_only')" = on
test "$(query studio_reader <<< 'SELECT edition FROM summary_runs')" = visible
test "$(query studio_reader <<< 'SELECT answer FROM summary_calls')" = 1
for statement in 'SELECT * FROM public.auth_user' 'SELECT * FROM public.catalog_airun' \
    'UPDATE public.catalog_pipelinerun SET status=NULL' 'CREATE TABLE public.rogue(id int)' \
    'SET ROLE almonium_studio_prod'; do
    if query studio_reader <<< "SET default_transaction_read_only=off; $statement"; then
        echo "Unexpected permission: $statement" >&2
        exit 1
    fi
done
query almonium_studio_prod <<< "UPDATE catalog_work SET visibility='private' WHERE id=1"
test "$(query studio_reader <<< 'SELECT count(*) FROM summary_calls')" = 0
