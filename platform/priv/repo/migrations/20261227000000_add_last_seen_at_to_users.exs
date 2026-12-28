defmodule Platform.Repo.Migrations.AddLastSeenAtToUsers do
  use Ecto.Migration

  def change do
    alter table(:users) do
      add :last_seen_at, :naive_datetime
    end
  end
end
