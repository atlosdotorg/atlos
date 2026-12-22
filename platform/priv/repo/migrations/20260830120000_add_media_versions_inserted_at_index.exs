defmodule Platform.Repo.Migrations.AddMediaVersionsInsertedAtIndex do
  use Ecto.Migration
  # Migrations are still serialized between containers, by the advisory lock in `config.exs`
  @disable_ddl_transaction true

  def up do
    # An interrupted concurrent build leaves an invalid index behind
    drop_if_exists index(:media_versions, [:inserted_at], concurrently: true)
    create index(:media_versions, [:inserted_at], concurrently: true)
  end

  def down do
    drop_if_exists index(:media_versions, [:inserted_at], concurrently: true)
  end
end
