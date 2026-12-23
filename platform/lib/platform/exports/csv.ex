defmodule Platform.Exports.CSV do
  @moduledoc """
  Creates spreadsheets of incidents.
  """

  alias Platform.Accounts.User
  alias Platform.Material
  alias Platform.Material.Attribute
  alias Platform.Material.Media
  alias Platform.Permissions
  alias Platform.Projects

  @doc """
  Returns a stream of the contents of the spreadsheet.

  `ids` are the IDs of the incidents to include, in order, and the IDs of their projects. `on_progress`
  is called with `%{incidents_done: count}` as we make progress.
  """
  def stream(ids, %User{} = user, on_progress \\ fn _ -> :ok end) do
    # We need to know all of the columns before we can write the first row. We determine them up
    # front, so that we don't need to hold the full contents of all of the incidents in memory.
    media_ids = Enum.map(ids, &elem(&1, 0))
    project_ids = ids |> Enum.map(&elem(&1, 1)) |> Enum.uniq()

    # Geolocation is redundant: it's in the latitude and longitude columns
    core_names =
      (~w(slug inserted_at updated_at latitude longitude) ++
         Enum.map(Attribute.attribute_names(), &to_string/1))
      |> List.delete("geolocation")

    source_names = Enum.map(1..Material.max_visible_media_versions(media_ids)//1, &"source_#{&1}")

    columns = Map.new(project_ids, &{&1, project_columns(Projects.get_project!(&1), core_names)})

    custom_names = project_ids |> Enum.flat_map(&columns[&1].custom_names) |> Enum.uniq()

    media_ids
    |> Material.stream_media_by_ids(for_user: user, preload_updates: false)
    |> Stream.with_index()
    |> Stream.map(fn {media, index} ->
      on_progress.(%{incidents_done: index})
      media
    end)
    # In case an incident was moved to another project just now
    |> Stream.filter(&is_map_key(columns, &1.project_id))
    |> Stream.map(&row(&1, columns[&1.project_id], user))
    |> CSV.encode(headers: core_names ++ source_names ++ custom_names, escape_formulas: true)
  end

  # Which columns the project's incidents have. This is the same for all of the project's incidents,
  # and there can be many thousands of them, so we only determine it once per project.
  defp project_columns(project, core_names) do
    custom_attributes =
      Attribute.attributes(project: project)
      |> Enum.filter(&(&1.schema_field == :project_attributes))
      |> Enum.map(&{to_string(Attribute.standardized_label(&1, project: project)), &1})

    custom_names = Enum.map(custom_attributes, &elem(&1, 0))
    allowed_names = MapSet.new(core_names ++ custom_names)

    core_fields =
      for key <- %Media{} |> Map.from_struct() |> Map.keys(),
          attr = Attribute.get_attribute_by_schema_field(key, project: project),
          name = key |> to_string() |> String.replace_prefix("attr_", ""),
          MapSet.member?(allowed_names, name),
          do: {key, name, attr}

    %{
      core_fields: core_fields,
      custom_attributes: custom_attributes,
      custom_names: custom_names
    }
  end

  defp row(%Media{} = media, columns, user) do
    # Finds custom attribute values by ID, since projects can have a large number of attributes
    custom_values = Enum.group_by(media.project_attributes, & &1.id)

    {lon, lat} =
      if is_nil(media.attr_geolocation), do: {nil, nil}, else: media.attr_geolocation.coordinates

    base_fields = [
      {"slug", media.slug},
      {"inserted_at", media.inserted_at},
      {"updated_at", media.updated_at},
      {"latitude", lat},
      {"longitude", lon}
    ]

    core_fields =
      for {key, name, attr} <- columns.core_fields,
          Permissions.can_view_attribute?(user, media, attr),
          do: {name, Map.get(media, key)}

    custom_fields =
      for {name, attr} <- columns.custom_attributes,
          Permissions.can_view_attribute?(user, media, attr) do
        media = %{media | project_attributes: Map.get(custom_values, attr.name, [])}
        {name, Material.get_attribute_value(media, attr, format_dates: true)}
      end

    sources =
      media.versions
      |> Enum.filter(&(&1.visibility == :visible))
      |> Enum.sort_by(& &1.scoped_id)
      |> Enum.with_index(1)
      |> Enum.map(fn {version, index} -> {"source_#{index}", version.source_url} end)

    Map.new(base_fields ++ core_fields ++ custom_fields ++ sources, fn {name, value} ->
      {name, format_value(value)}
    end)
  end

  # Lists of structs that contain a user, like assignees, are shown as usernames
  defp format_value([%{user: %User{}} | _] = value),
    do: Enum.map_join(value, ", ", & &1.user.username)

  defp format_value([_ | _] = value), do: Enum.join(value, ", ")
  defp format_value(value), do: value
end
