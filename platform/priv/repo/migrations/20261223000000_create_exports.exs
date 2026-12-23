defmodule Platform.Repo.Migrations.CreateExports do
  use Ecto.Migration

  def change do
    create table(:exports, primary_key: false) do
      add :id, :binary_id, primary_key: true
      # We keep the row if the user or project is deleted, so that we know to delete the file
      add :user_id, references(:users, type: :binary_id, on_delete: :nilify_all)
      add :project_id, references(:projects, type: :binary_id, on_delete: :nilify_all)

      add :type, :string, null: false
      add :status, :string, null: false
      add :params, :map, null: false, default: %{}

      # Every project whose data is in the export, and the user's role in it
      add :project_roles, :map, null: false, default: %{}

      add :incidents_done, :integer, null: false, default: 0
      add :incidents_total, :integer

      add :attempts, :integer, null: false, default: 0
      add :file_key, :string
      add :upload_id, :text
      add :file_size, :bigint
      add :missing_files, :integer, null: false, default: 0
      add :completed_at, :utc_datetime
      add :expires_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create index(:exports, [:user_id, :inserted_at])
    create index(:exports, [:project_id])
    create index(:exports, [:status])
  end
end
