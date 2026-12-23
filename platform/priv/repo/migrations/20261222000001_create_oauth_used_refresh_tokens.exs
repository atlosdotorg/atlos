defmodule Platform.Repo.Migrations.CreateOAuthUsedRefreshTokens do
  use Ecto.Migration

  def change do
    # Refresh tokens that have been exchanged for new ones (as SHA-256 hashes),
    # kept so that reuse of a stolen token can be detected.
    create table(:oauth_used_refresh_tokens, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :token_hash, :binary, null: false

      add :grant_id, references(:oauth_grants, type: :binary_id, on_delete: :delete_all),
        null: false

      add :used_at, :utc_datetime, null: false
    end

    create unique_index(:oauth_used_refresh_tokens, [:token_hash])
    create index(:oauth_used_refresh_tokens, [:grant_id])
  end
end
