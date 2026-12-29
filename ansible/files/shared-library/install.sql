-- Run only inside the PostgreSQL container. A single, private login connects
-- staging to the published columns. Neither application needs its password.
\set ON_ERROR_STOP on
\connect almonium_staging
SET search_path = pg_catalog;
CREATE EXTENSION IF NOT EXISTS postgres_fdw WITH SCHEMA public;
CREATE SERVER IF NOT EXISTS published_library FOREIGN DATA WRAPPER postgres_fdw
    OPTIONS (host 'postgres', dbname 'almonium', connect_timeout '4',
             updatable 'false', truncatable 'false', fetch_size '512', use_remote_estimate 'true');

-- A named mapping would expose its password to that user in pg_user_mappings.
-- Only the server owner can read a PUBLIC mapping. Limit USAGE to staging.
REVOKE ALL ON FOREIGN SERVER published_library FROM PUBLIC;
DO $$
DECLARE
    secret text;
BEGIN
    IF NOT EXISTS (SELECT FROM pg_foreign_server s JOIN pg_foreign_data_wrapper w ON s.srvfdw = w.oid
                    WHERE s.srvname = 'published_library' AND s.srvowner = current_user::regrole
                      AND w.fdwname = 'postgres_fdw'
                      AND s.srvoptions @> ARRAY['host=postgres','dbname=almonium','updatable=false','truncatable=false'])
    THEN RAISE EXCEPTION 'Unexpected published_library server'; END IF;
    IF NOT EXISTS (SELECT FROM pg_user_mappings WHERE srvname = 'published_library' AND umuser = 0)
    THEN
        IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'almonium_library_reader')
        THEN CREATE ROLE almonium_library_reader LOGIN NOINHERIT; END IF;
        secret := gen_random_uuid()::text || gen_random_uuid()::text;
        EXECUTE format('ALTER ROLE almonium_library_reader PASSWORD %L', secret);
        EXECUTE format('CREATE USER MAPPING FOR PUBLIC SERVER published_library
                        OPTIONS (user ''almonium_library_reader'', password %L)', secret);
    END IF;
END $$;
GRANT USAGE ON FOREIGN SERVER published_library TO almonium_staging;

\connect almonium
SET search_path = pg_catalog;
BEGIN;
SET LOCAL lock_timeout = '5s';
ALTER ROLE almonium_library_reader SET default_transaction_read_only = on;
ALTER ROLE almonium_library_reader SET statement_timeout = '15s';
GRANT CONNECT ON DATABASE almonium TO almonium_library_reader;
GRANT USAGE ON SCHEMA public TO almonium_library_reader;
GRANT SELECT (id, title, author, publication_year, language, word_count, original_book_id, translator, edition_slug, work_slug, source_hash, cover_url, original_language, cefr_level, edition_type, description, withdrawn_at, edition_note, chapter_count, adapts_to, literary_register, level_provisional, vocabulary, spelling, spelling_updated, outline, sample)
    ON public.book TO almonium_library_reader;
GRANT SELECT (id, wikidata_id, gutenberg_id, title, original_title, original_language, publication_year, author_display, authors, popularity, work_slug, production_status, production_free_from, updated_at, publisher, literary, series_wikidata_id, series_title, series_position, found_publication_year)
    ON public.catalog_work TO almonium_library_reader;
GRANT SELECT (id, catalog_work_id, text, language, kind, normalized)
    ON public.catalog_title TO almonium_library_reader;
GRANT SELECT (normalized, catalog_work_id)
    ON public.catalog_alias TO almonium_library_reader;
GRANT SELECT (id, catalog_work_id, kind, language, reference, label, translation, translators, edition)
    ON public.catalog_text_source TO almonium_library_reader;
GRANT SELECT (download_url, verdict, checked_at)
    ON public.catalog_source_shape TO almonium_library_reader;
GRANT SELECT (person, biography, guide, photo, file_name, credit)
    ON public.author_profile TO almonium_library_reader;
GRANT SELECT (work_slug, language, hook, why_read, updated_at)
    ON public.book_pitch TO almonium_library_reader;
GRANT SELECT (work_slug, scheme, codes, updated_at)
    ON public.book_subjects TO almonium_library_reader;
GRANT SELECT (work_slug, country, source)
    ON public.work_rights_block TO almonium_library_reader;
GRANT SELECT (content_hash, summary)
    ON public.sense_comparison TO almonium_library_reader;
COMMIT;
