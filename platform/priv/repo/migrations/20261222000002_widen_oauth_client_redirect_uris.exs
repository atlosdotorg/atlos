defmodule Platform.Repo.Migrations.WidenOAuthClientRedirectUris do
  use Ecto.Migration

  def change do
    # Redirect URIs may be up to 2,000 characters (see Platform.OAuth.Client)
    alter table(:oauth_clients) do
      modify :redirect_uris, {:array, :text},
        null: false,
        default: [],
        from: {{:array, :string}, null: false, default: []}
    end
  end
end
