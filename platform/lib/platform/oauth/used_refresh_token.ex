defmodule Platform.OAuth.UsedRefreshToken do
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: true}
  @foreign_key_type :binary_id
  schema "oauth_used_refresh_tokens" do
    field :token_hash, :binary
    field :used_at, :utc_datetime

    belongs_to :grant, Platform.OAuth.Grant
  end
end
