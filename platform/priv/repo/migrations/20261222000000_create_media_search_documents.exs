defmodule Platform.Repo.Migrations.CreateMediaSearchDocuments do
  use Ecto.Migration

  # Moves the search data for `media` into its own table, maintained by a trigger.
  #
  # Compared to the generated `searchable` / `searchable_text` columns on `media`:
  #
  #  - It only indexes attribute *values*. The generated columns include the raw attribute JSON, so
  #    every incident matched a search for "value" or "project_id", and most of the index was UUIDs.
  #  - `body` is stored lowercase, so that substring search can use LIKE rather than ILIKE (which has
  #    to lowercase the entire document again for each candidate row).
  #  - The trigger only fires when a column that is actually searchable changes.
  #
  # We run outside a transaction so that we don't block writes to `media` during the backfill. The
  # trigger is created first, so concurrent edits are captured; every step is safe to re-run, and
  # skips what's already done (so we still finish if the container is restarted for taking too long).
  # (Migrations are still serialized between containers, by the advisory lock in `config.exs`.)
  @disable_ddl_transaction true

  @batch_size 500

  def up do
    execute("""
    CREATE TABLE IF NOT EXISTS media_search_documents (
      media_id uuid PRIMARY KEY REFERENCES media(id) ON DELETE CASCADE,
      body text NOT NULL,
      searchable tsvector NOT NULL
    )
    """)

    # All string and number values in a JSON document (but not the keys), one per line
    execute("""
    CREATE OR REPLACE FUNCTION jsonb_values_as_text(doc jsonb) RETURNS text
    LANGUAGE sql IMMUTABLE PARALLEL SAFE AS $$
      SELECT coalesce(string_agg(v #>> '{}', E'\\n'), '')
      FROM jsonb_path_query(doc, 'strict $.**') v
      WHERE jsonb_typeof(v) IN ('string', 'number')
    $$
    """)

    execute("""
    CREATE OR REPLACE FUNCTION media_search_body(m media) RETURNS text
    LANGUAGE sql STABLE PARALLEL SAFE AS $$
      SELECT lower(concat_ws(' ',
        m.slug,
        m.attr_description,
        m.attr_more_info,
        m.attr_general_location,
        m.attr_status,
        array_to_string(m.attr_restrictions, ' '),
        array_to_string(m.attr_sensitive, ' '),
        jsonb_values_as_text(jsonb_path_query_array(m.project_attributes, '$[*].value')),
        jsonb_values_as_text(m.auto_metadata)
      ))
    $$
    """)

    # Weights match those of the generated column that this replaces
    execute("""
    CREATE OR REPLACE FUNCTION media_search_vector(m media) RETURNS tsvector
    LANGUAGE sql STABLE PARALLEL SAFE AS $$
      SELECT
        setweight(to_tsvector('simple', coalesce(m.slug, '')), 'A') ||
        setweight(to_tsvector('simple', coalesce(m.attr_description, '')), 'A') ||
        setweight(to_tsvector('simple', coalesce(m.attr_more_info, '')), 'B') ||
        setweight(jsonb_to_tsvector('simple', coalesce(jsonb_path_query_array(m.project_attributes, '$[*].value'), '[]'), '"string"'), 'B') ||
        setweight(to_tsvector('simple', coalesce(m.attr_general_location, '')), 'C') ||
        setweight(to_tsvector('simple', coalesce(array_to_string(m.attr_restrictions, ' '), '')), 'C') ||
        setweight(to_tsvector('simple', coalesce(array_to_string(m.attr_sensitive, ' '), '')), 'C') ||
        setweight(to_tsvector('simple', coalesce(m.attr_status, '')), 'C') ||
        setweight(jsonb_to_tsvector('simple', coalesce(m.auto_metadata, '{}'), '"string"'), 'D')
    $$
    """)

    execute("""
    CREATE OR REPLACE FUNCTION refresh_media_search_document() RETURNS trigger
    LANGUAGE plpgsql AS $$
    BEGIN
      INSERT INTO media_search_documents (media_id, body, searchable)
      VALUES (NEW.id, media_search_body(NEW), media_search_vector(NEW))
      ON CONFLICT (media_id) DO UPDATE
      SET body = EXCLUDED.body, searchable = EXCLUDED.searchable;

      RETURN NULL;
    END
    $$
    """)

    # If we're re-running after an interruption, keep the existing trigger: if it were dropped and
    # recreated, edits in between wouldn't be captured, and the backfill skips existing documents.
    execute("""
    DO $$
    BEGIN
      IF NOT EXISTS (
        SELECT 1 FROM pg_trigger
        WHERE tgname = 'media_search_document_refresh' AND tgrelid = 'media'::regclass
      ) THEN
        CREATE TRIGGER media_search_document_refresh
        AFTER INSERT OR UPDATE OF
          slug, attr_description, attr_more_info, attr_general_location, attr_status,
          attr_restrictions, attr_sensitive, project_attributes, auto_metadata
        ON media
        FOR EACH ROW EXECUTE FUNCTION refresh_media_search_document();
      END IF;
    END
    $$
    """)

    flush()
    backfill()

    create_search_index("media_search_documents_searchable_index", "searchable")

    # Managed Postgres providers may require pg_trgm to be allowlisted before it can be created.
    # Substring search works without this index -- it's just slower -- so we don't want a missing
    # extension to prevent Atlos from starting.
    execute("""
    DO $$
    BEGIN
      CREATE EXTENSION IF NOT EXISTS pg_trgm;
    EXCEPTION WHEN insufficient_privilege OR undefined_file OR feature_not_supported THEN
      RAISE WARNING 'pg_trgm is unavailable (%); substring search on incidents will be slow', SQLERRM;
    END
    $$
    """)

    flush()

    if repo().query!("SELECT 1 FROM pg_extension WHERE extname = 'pg_trgm'").num_rows > 0 do
      create_search_index("media_search_documents_body_index", "body gin_trgm_ops")
    end

    execute("ANALYZE media_search_documents")
  end

  def down do
    execute("DROP TRIGGER IF EXISTS media_search_document_refresh ON media")
    execute("DROP FUNCTION IF EXISTS refresh_media_search_document()")
    execute("DROP FUNCTION IF EXISTS media_search_body(media)")
    execute("DROP FUNCTION IF EXISTS media_search_vector(media)")
    execute("DROP FUNCTION IF EXISTS jsonb_values_as_text(jsonb)")
    execute("DROP TABLE IF EXISTS media_search_documents")
  end

  # The trigger writes to `media_search_documents`, so anything that locks it against writes (like a
  # non-concurrent index build or drop) would block edits to `media`.
  defp create_search_index(name, expression) do
    # If we're re-running after being killed, Postgres may still be working on the previous run's
    # index. This lock waits for that, but doesn't conflict with reads or writes.
    repo().transaction(
      fn ->
        repo().query!(
          "LOCK TABLE media_search_documents IN SHARE UPDATE EXCLUSIVE MODE",
          [],
          timeout: :infinity
        )
      end,
      timeout: :infinity
    )

    valid_index =
      repo().query!(
        "SELECT 1 FROM pg_index WHERE indexrelid = to_regclass('#{name}') AND indisvalid"
      )

    if valid_index.num_rows == 0 do
      # An interrupted concurrent build leaves an invalid index behind
      execute("DROP INDEX CONCURRENTLY IF EXISTS #{name}")

      execute(
        "CREATE INDEX CONCURRENTLY #{name} ON media_search_documents USING gin (#{expression})"
      )

      flush()
    end
  end

  # Walks `media` in primary key order, a batch per transaction
  defp backfill(after_id \\ nil) do
    result =
      repo().query!(
        """
        WITH batch AS (
          SELECT m.id FROM media m
          WHERE $1::uuid IS NULL OR m.id > $1::uuid
          ORDER BY m.id
          LIMIT #{@batch_size}
          -- Prevents incidents from being deleted while we index them
          FOR KEY SHARE
        ), inserted AS (
          INSERT INTO media_search_documents (media_id, body, searchable)
          SELECT m.id, media_search_body(m), media_search_vector(m)
          FROM media m
          WHERE m.id IN (SELECT id FROM batch)
            AND NOT EXISTS (SELECT 1 FROM media_search_documents d WHERE d.media_id = m.id)
          ON CONFLICT (media_id) DO NOTHING
        )
        SELECT id FROM batch ORDER BY id DESC LIMIT 1
        """,
        [after_id],
        timeout: :infinity
      )

    case result.rows do
      [] -> :ok
      [[last_id]] -> backfill(last_id)
    end
  end
end
