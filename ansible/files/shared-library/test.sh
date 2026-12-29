#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
container=$(docker run --rm -d --hostname postgres -e POSTGRES_PASSWORD="$(openssl rand -hex 24)" postgres:16.16)
trap 'docker rm -f "$container" >/dev/null' EXIT
for attempt in {1..45}; do
    if docker exec "$container" pg_isready -h 127.0.0.1 -U postgres -q; then break; fi
    sleep 1
done
query() {
    docker exec -i "$container" psql -XwAtq -v ON_ERROR_STOP=1 -U "$1" -d "$2"
}
query postgres postgres <<'SQL'
CREATE ROLE almonium_staging LOGIN;
CREATE DATABASE almonium_staging OWNER almonium_staging;
CREATE DATABASE almonium;
REVOKE CONNECT, TEMP ON DATABASE almonium FROM PUBLIC;
SQL
query postgres almonium <<'SQL'
CREATE TABLE user_core (id int);
CREATE TABLE catalog_search (query text);
CREATE TABLE sense_comparison_request (user_id int);
CREATE TABLE book (id text, title text, author text, publication_year text, language text, word_count text, original_book_id text, translator text, edition_slug text, work_slug text, source_hash text, cover_url text, original_language text, cefr_level text, edition_type text, description text, withdrawn_at text, edition_note text, chapter_count text, adapts_to text, literary_register text, level_provisional text, vocabulary text, spelling text, spelling_updated text, outline text, sample text);
CREATE TABLE catalog_work (id text, wikidata_id text, gutenberg_id text, title text, original_title text, original_language text, publication_year text, author_display text, authors text, popularity text, work_slug text, production_status text, production_free_from text, updated_at text, publisher text, literary text, series_wikidata_id text, series_title text, series_position text, found_publication_year text);
CREATE TABLE catalog_title (id text, catalog_work_id text, text text, language text, kind text, normalized text);
CREATE TABLE catalog_alias (normalized text, catalog_work_id text, created_by_user_id int);
CREATE TABLE catalog_text_source (id text, catalog_work_id text, kind text, language text, reference text, label text, translation text, translators text, edition text);
CREATE TABLE catalog_source_shape (download_url text, verdict text, checked_at text);
CREATE TABLE author_profile (person text, biography text, guide text, photo text, file_name text, credit text, leased_until timestamp);
CREATE TABLE book_pitch (work_slug text, language text, hook text, why_read text, updated_at text);
CREATE TABLE book_subjects (work_slug text, scheme text, codes text, updated_at text);
CREATE TABLE work_rights_block (work_slug text, country text, source text);
CREATE TABLE sense_comparison (content_hash text, summary text, prompt_tokens int);
INSERT INTO book(title) VALUES ('Frankenstein');
SQL
for pass in 1 2; do query postgres postgres <install.sql; done
query almonium_staging almonium_staging <<'SQL'
CREATE FOREIGN TABLE book(title text) SERVER published_library;
CREATE FOREIGN TABLE user_core(id int) SERVER published_library;
CREATE FOREIGN TABLE catalog_search(query text) SERVER published_library;
CREATE FOREIGN TABLE catalog_alias(created_by_user_id int) SERVER published_library;
CREATE FOREIGN TABLE author_profile(leased_until timestamp) SERVER published_library;
CREATE FOREIGN TABLE sense_comparison(prompt_tokens int) SERVER published_library;
CREATE FOREIGN TABLE sense_comparison_request(user_id int) SERVER published_library;
SQL
stage() {
    query almonium_staging almonium_staging <<<"$1"
}
[[ $(stage 'SELECT title FROM book') == Frankenstein ]]
[[ $(stage "SELECT umoptions IS NULL FROM pg_user_mappings WHERE srvname='published_library'") == t ]]
for table in user_core catalog_search catalog_alias author_profile sense_comparison sense_comparison_request; do
    error=$(stage "SELECT * FROM $table" 2>&1 || true)
    [[ $error == *"permission denied"* ]] || { echo "Unexpected read access to $table"; exit 1; }
done
if stage "UPDATE book SET title='changed'" 2>/dev/null; then exit 1; fi
[[ $(query postgres almonium <<<"SELECT has_column_privilege('almonium_library_reader','book','title','UPDATE')") == f ]]
query postgres almonium <<<"UPDATE book SET title='Emma'"
[[ $(stage 'SELECT title FROM book') == Emma ]]
echo 'Published changes visible. Private columns, login details and writes refused.'
