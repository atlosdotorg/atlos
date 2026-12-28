defmodule Platform.Repo.Migrations.AddPublishingSettingsToProjects do
  use Ecto.Migration

  def change do
    alter table(:projects) do
      add :publishing_settings, :map
    end
  end
end
