defmodule Platform.Publishing.Settings do
  @moduledoc """
  What a project owner has chosen to publish.

  Everything here is opt-in: an incident, field or file that these settings do
  not name is not published.
  """

  use Ecto.Schema
  import Ecto.Changeset

  # The only core attributes that can be published. Status, assignees, tags and
  # restrictions describe the investigation rather than the incident, so they
  # are deliberately not offered.
  @core_fields [:date, :time, :geolocation, :geolocation_resolution, :more_info]

  @primary_key false
  embedded_schema do
    field(:incident_scope, Ecto.Enum, values: [:by_status, :all, :selected], default: :by_status)
    # Used when the scope is `:by_status`
    field(:statuses, {:array, :string}, default: ["Completed"])
    # Used when the scope is `:selected`
    field(:incident_ids, {:array, :binary_id}, default: [])

    # Incidents marked "Personal Information Visible" are left out unless they
    # are also listed here, whatever the scope.
    field(:personal_information_incident_ids, {:array, :binary_id}, default: [])

    field(:core_fields, {:array, Ecto.Enum}, values: @core_fields, default: [:date, :geolocation])
    field(:custom_field_ids, {:array, :binary_id}, default: [])

    # Whether to publish copies of media, or only link to where it came from.
    # There is no default: the owner has to choose.
    field(:source_media, Ecto.Enum, values: [:files, :links])

    # The optional intro page
    field(:intro_enabled, :boolean, default: false)
    field(:intro_headline, :string, default: "")
    field(:intro_text, :string, default: "")

    # An optional image: the name of its stored file, and whether it is a logo in the
    # top bar or goes across the whole page above it
    field(:header_image, :string)
    field(:header_style, Ecto.Enum, values: [:logo, :banner], default: :logo)

    # Where readers can report a correction: an email address or a web address
    field(:corrections_contact, :string, default: "")

    # Who provides the background map. Readers' browsers fetch it straight from
    # the provider; Atlos never serves or pays for it.
    #   - `:openfreemap`: free, and needs no account
    #   - `:custom`: the owner's own provider, as the address of a map style
    #   - `:outline`: country outlines that ship with the site, so nothing is
    #     requested from anyone else
    field(:map_provider, Ecto.Enum,
      values: [:openfreemap, :custom, :outline],
      default: :openfreemap
    )

    field(:map_style_url, :string, default: "")
  end

  def core_fields(), do: @core_fields

  def changeset(settings \\ %__MODULE__{}, attrs) do
    settings
    # The image's name says which stored file is published, so it's never taken from a
    # form; see `Platform.Publishing.save_header_image/3`
    |> cast(attrs, __MODULE__.__schema__(:fields) -- [:header_image])
    |> validate_required([:incident_scope, :map_provider, :header_style])
    |> validate_length(:intro_headline, max: 120)
    |> validate_length(:intro_text, max: 3000)
    |> validate_change(:corrections_contact, &validate_contact/2)
    |> validate_map_style()
  end

  @doc """
  Whether the owner has made every choice that has no default.
  """
  def complete?(%__MODULE__{source_media: source_media}), do: not is_nil(source_media)

  @doc "Builds validated settings. Returns `{:ok, settings}` or `{:error, changeset}`."
  def new(attrs) do
    attrs |> changeset() |> validate_required([:source_media]) |> apply_action(:insert)
  end

  # An empty one takes the link away again
  defp validate_contact(_field, ""), do: []

  defp validate_contact(field, contact) do
    if web_address?(contact) or contact =~ ~r/\A[^\s@<>"?&]+@[^\s@<>"?&]+\.[^\s@<>"?&]+\z/ do
      []
    else
      [{field, "must be an email address or start with https://"}]
    end
  end

  defp validate_map_style(changeset) do
    if get_field(changeset, :map_provider) == :custom do
      changeset
      |> validate_required([:map_style_url], message: "add the address of your map style")
      |> validate_change(:map_style_url, fn field, url ->
        if web_address?(url), do: [], else: [{field, "must start with https://"}]
      end)
    else
      changeset
    end
  end

  defp web_address?(url) do
    case URI.parse(url) do
      %URI{scheme: "https", host: host} when is_binary(host) and host != "" -> not (url =~ ~r/\s/)
      _ -> false
    end
  end
end
