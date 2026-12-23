defmodule Platform.Repo.Migrations.AddMediaVersionsInsertedAtIndex do
  use Ecto.Migration
  @disable_ddl_transaction true
  @disable_migration_lock true

  @index_name "media_versions_inserted_at_index"

  # An interrupted concurrent build leaves behind an invalid index with the same
  # name, which would otherwise make every retry of this migration fail (or, with
  # IF NOT EXISTS alone, wrongly succeed).
  def up do
    # If an interrupted attempt is still building in Postgres, this waits for it, so
    # an index that is invalid afterwards really is a leftover.
    create_if_not_exists recency_index()
    flush()

    if invalid?() do
      drop recency_index()
      create recency_index()
    end
  end

  def down do
    drop_if_exists recency_index()
  end

  defp recency_index do
    index(:media_versions, [:inserted_at], name: @index_name, concurrently: true)
  end

  defp invalid? do
    %{rows: [[valid]]} =
      repo().query!("SELECT indisvalid FROM pg_index WHERE indexrelid = to_regclass($1::text)", [
        @index_name
      ])

    not valid
  end
end
