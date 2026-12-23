defmodule Platform.Repo.Migrations.AddOAuthClientToUpdates do
  use Ecto.Migration

  def change do
    # The OAuth client (e.g. an AI agent connected over MCP) that a user acted
    # through, if any. Clients with recorded activity can't be deleted, since
    # that would make an agent's actions look like the user's own.
    alter table(:updates) do
      add :oauth_client_id, references(:oauth_clients, type: :binary_id, on_delete: :restrict)
    end
  end
end
