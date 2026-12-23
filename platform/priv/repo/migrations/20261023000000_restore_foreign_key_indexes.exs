defmodule Platform.Repo.Migrations.RestoreForeignKeyIndexes do
  use Ecto.Migration

  # The UUID primary key migrations (2023-09) recreated these foreign key columns but not their
  # indexes, so every preload of updates/versions and every per-user feed was a sequential scan.
  @disable_ddl_transaction true

  def up do
    for index <- indexes() do
      # An interrupted concurrent build leaves an invalid index behind, which Postgres doesn't use
      if invalid?(index), do: drop(index)
      create_if_not_exists index
    end
  end

  def down do
    for index <- indexes(), do: drop_if_exists(index)
  end

  defp indexes do
    [
      index(:updates, [:media_id, :inserted_at], concurrently: true),
      index(:updates, [:user_id, :inserted_at], concurrently: true),
      index(:media_versions, [:media_id], concurrently: true),
      index(:media, [:project_id, :inserted_at], concurrently: true),
      index(:notifications, [:user_id, :media_id], concurrently: true),
      index(:notifications, [:media_id], concurrently: true),
      index(:media_subscriptions, [:media_id], concurrently: true)
    ]
  end

  defp invalid?(index) do
    result =
      repo().query!(
        "SELECT 1 FROM pg_index WHERE indexrelid = to_regclass('#{index.name}') AND NOT indisvalid"
      )

    result.num_rows > 0
  end
end
