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
  end

  def core_fields(), do: @core_fields

  def changeset(settings \\ %__MODULE__{}, attrs) do
    settings
    |> cast(attrs, __MODULE__.__schema__(:fields))
    |> validate_required([:incident_scope, :source_media])
  end

  @doc "Builds validated settings. Returns `{:ok, settings}` or `{:error, changeset}`."
  def new(attrs), do: attrs |> changeset() |> apply_action(:insert)
end
