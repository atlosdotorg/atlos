defmodule Platform.Repo.Migrations.DropMediaSearchableColumns do
  use Ecto.Migration

  # `media_search_documents` replaced these generated columns. Postgres recomputes them on *every*
  # change to an incident, even if the change isn't searchable (e.g., `updated_at`).
  #
  # Only deploy this once no running container uses the columns, i.e., after the release that
  # includes 20261222000000_create_media_search_documents.
  def up do
    # Dropping a column is quick, but it needs an exclusive lock on `media`. If something else is
    # holding a lock, fail (and retry on the next start) rather than block every other query.
    execute("SET LOCAL lock_timeout = '10s'")
    execute("ALTER TABLE media DROP COLUMN searchable, DROP COLUMN searchable_text")
  end

  # Slow for large instances: this rewrites the entire table
  def down do
    execute("""
    ALTER TABLE media
      ADD COLUMN searchable_text text
      GENERATED ALWAYS AS (
        COALESCE(slug, '') || ' ' ||
        COALESCE(attr_description, '') || ' ' ||
        COALESCE(attr_more_info, '') || ' ' ||
        COALESCE(attr_general_location, '') || ' ' ||
        COALESCE(attr_status, '') || ' ' ||
        COALESCE(imm_array_to_string(attr_restrictions, ' ', ''), '') || ' ' ||
        COALESCE(imm_array_to_string(attr_sensitive, ' ', ''), '') || ' ' ||
        COALESCE(project_attributes::text, '') || ' ' ||
        COALESCE(auto_metadata::text, '')
      ) STORED
    """)

    execute("""
    ALTER TABLE media
      ADD COLUMN searchable tsvector
      GENERATED ALWAYS AS (
        setweight(to_tsvector('simple', coalesce(slug, '')), 'A') ||
        setweight(to_tsvector('simple', coalesce(attr_description, '')), 'A') ||
        setweight(to_tsvector('simple', coalesce(attr_more_info, '')), 'B') ||
        setweight(jsonb_to_tsvector('simple', coalesce(project_attributes, '{}'), '"string"'), 'B') ||
        setweight(to_tsvector('simple', coalesce(attr_general_location, '')), 'C') ||
        setweight(to_tsvector('simple', imm_array_to_string(attr_restrictions, ' ', ' ')), 'C') ||
        setweight(to_tsvector('simple', imm_array_to_string(attr_sensitive, ' ', ' ')), 'C') ||
        setweight(to_tsvector('simple', coalesce(attr_status, '')), 'C') ||
        setweight(jsonb_to_tsvector('simple', coalesce(auto_metadata, '{}'), '"string"'), 'D')
      ) STORED
    """)

    create index(:media, ["searchable"], using: "GIN")
  end
end
