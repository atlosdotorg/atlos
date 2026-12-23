defmodule Platform.Material.MediaSearchDocument do
  @moduledoc """
  The searchable text of an incident. Rows are maintained by a database trigger on `media` (see the
  `CreateMediaSearchDocuments` migration), so this schema should only ever be used for reading.
  """

  use Ecto.Schema

  @primary_key false
  schema "media_search_documents" do
    belongs_to(:media, Platform.Material.Media, type: :binary_id, primary_key: true)

    # Everything searchable, in lowercase. Used for substring search.
    field(:body, :string, load_in_query: false)

    # Computed tsvector; we tell Ecto it's an array of maps so we can use it in queries
    field(:searchable, {:array, :map}, load_in_query: false)
  end
end
