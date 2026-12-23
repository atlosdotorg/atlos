defmodule PlatformWeb.ExportController do
  require Logger
  use PlatformWeb, :controller

  alias Platform.Material
  alias Material.Attribute
  alias Material.MediaSearch
  alias Material.Media
  alias PlatformWeb.HTTPDownload
  alias Platform.Permissions
  alias Platform.Projects
  alias Platform.Utils

  # Which columns the project's incidents have. This is the same for all of the project's incidents,
  # and there can be many thousands of them, so we only determine it once per project.
  defp project_columns(project, fields_excluding_custom) do
    custom_attributes =
      Attribute.attributes(project: project)
      |> Enum.filter(&(&1.schema_field == :project_attributes))
      |> Enum.map(&{Attribute.standardized_label(&1, project: project), &1})

    custom_names = Enum.map(custom_attributes, fn {label, _} -> format_field_name(label) end)
    allowed_names = MapSet.new(Enum.map(fields_excluding_custom, &to_string/1) ++ custom_names)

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

  defp format_media(%Material.Media{} = media, columns, user) do
    # Finds custom attribute values by ID, since projects can have a large number of attributes
    custom_values = Enum.group_by(media.project_attributes, & &1.id)

    {lon, lat} =
      if is_nil(media.attr_geolocation) do
        {nil, nil}
      else
        media.attr_geolocation.coordinates
      end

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
      for {label, attr} <- columns.custom_attributes,
          Permissions.can_view_attribute?(user, media, attr) do
        value =
          Material.get_attribute_value(
            %{media | project_attributes: Map.get(custom_values, attr.name, [])},
            attr,
            format_dates: true
          )

        {format_field_name(label), value}
      end

    sources =
      media.versions
      |> Enum.filter(&(&1.visibility == :visible))
      |> Enum.sort_by(& &1.scoped_id)
      |> Enum.with_index(1)
      |> Enum.map(fn {item, idx} -> {"source_" <> to_string(idx), item.source_url} end)

    Map.new(base_fields ++ core_fields ++ custom_fields ++ sources, fn {name, value} ->
      {name, format_value(value)}
    end)
  end

  # Match lists of structs that contain a user field and format them
  # into comma-separated usernames (this is used, e.g., for assignees)
  defp format_value([%{user: %Platform.Accounts.User{}} | _] = value),
    do: value |> Enum.map(fn %{user: user} -> user.username end) |> Enum.join(", ")

  defp format_value([_ | _] = value), do: Enum.join(value, ", ")
  defp format_value(value), do: value

  defp format_field_name(name) do
    name
    |> to_string()
  end

  def create_csv_export(conn, params) do
    c = MediaSearch.changeset(params)
    {full_query, _} = MediaSearch.search_query(c)
    final_query = MediaSearch.filter_viewable(full_query, conn.assigns.current_user)
    user = conn.assigns.current_user

    # We need to know all of the columns before we can write the first row. We determine them up
    # front, so that we don't need to hold the full contents of all of the incidents in memory.
    ids = Material.query_media_and_project_ids(final_query, for_user: user)
    media_ids = Enum.map(ids, &elem(&1, 0))
    max_num_versions = Material.max_visible_media_versions(media_ids)

    fields_excluding_custom =
      [:slug, :inserted_at, :updated_at, :latitude, :longitude] ++
        Attribute.attribute_names() ++
        Enum.map(1..max_num_versions, &("source_" <> to_string(&1)))

    # Remove "weird" fields that are redundant or not useful
    fields_excluding_custom =
      Enum.reject(fields_excluding_custom, fn field ->
        field in [:geolocation]
      end)

    project_ids = ids |> Enum.map(&elem(&1, 1)) |> Enum.uniq()

    columns =
      Map.new(project_ids, fn id ->
        {id, project_columns(Projects.get_project!(id), fields_excluding_custom)}
      end)

    custom_attribute_names =
      project_ids |> Enum.flat_map(&columns[&1].custom_names) |> Enum.uniq()

    Temp.track!()
    path = Temp.path!(suffix: "atlos-export.csv")
    file = File.open!(path, [:write, :raw, :delayed_write])

    media_ids
    |> Material.stream_media_by_ids(for_user: user, preload_updates: false)
    # In case an incident was moved to another project just now
    |> Stream.filter(&is_map_key(columns, &1.project_id))
    |> Stream.map(&format_media(&1, columns[&1.project_id], user))
    |> CSV.encode(
      headers: Enum.map(fields_excluding_custom, &format_field_name/1) ++ custom_attribute_names,
      escape_formulas: true
    )
    |> Enum.each(&IO.binwrite(file, &1))

    :ok = File.close(file)

    Platform.Auditor.log(:bulk_export, params, conn)

    # The filename should be atlos-export-YYYY-MM-DD.csv
    user_visible_filename = "atlos-export-#{Date.utc_today()}.csv"
    send_download(conn, {:file, path}, filename: user_visible_filename)
  end

  def create_project_full_export(conn, %{"project_id" => project_id}) do
    project = Projects.get_project!(project_id)

    if Permissions.can_export_full?(conn.assigns.current_user, project) do
      create_full_export(conn, %{"project_id" => project.id})
    else
      raise PlatformWeb.Errors.Unauthorized,
            "Only project managers and owners can export full data"
    end
  end

  defp create_full_export(conn, params) do
    c = MediaSearch.changeset(params)
    root_folder_name = "atlos-export-#{Date.utc_today()}"

    project_id = Map.get(params, "project_id")
    project = Projects.get_project!(project_id)

    readme_content = """
    This folder contains a comprehensive copy of the project "#{project.name}" and contains several different types of files and folders. This folder is organized as follows:

    - project.json includes general information about the project, including its name, description, and code; its attributes, their descriptions, types, and values; and whether or not the project is archived.
    - Each folder contains a single incident's data, which contains a metadata.json file, an updates.json file, and folders for each piece of source material.
    - The incident-level metadata.json file contains information about the incident's source material, including each file's hashes.
    - The incident-level updates.json file is a log of each update made to an incident, including who changed what data at what time.
    - Each piece of source material has a folder which contains visual media and a metadata.json file.
    - The source material-level metadata.json file contains information about the source material, including its hashes and source URL.
    """

    {full_query, _} = MediaSearch.search_query(c)
    final_query = MediaSearch.filter_viewable(full_query, conn.assigns.current_user)

    results =
      Stream.concat([
        final_query
        |> Material.query_media_and_project_ids(for_user: conn.assigns.current_user)
        |> Enum.map(&elem(&1, 0))
        |> Material.stream_media_by_ids(for_user: conn.assigns.current_user)
        |> Stream.chunk_every(100)
        |> Stream.flat_map(&Material.preencode_projects/1)
        |> Stream.flat_map(fn media ->
          media_slug = Media.slug_to_display(media)
          Logger.debug("Checking media #{media_slug}")

          media.versions
          # Permission checks need the version's media, and would otherwise load it separately
          |> Stream.map(&%{&1 | media: media})
          |> Stream.filter(&Permissions.can_view_media_version?(conn.assigns.current_user, &1))
          |> Stream.flat_map(fn version ->
            Logger.debug("Checking version #{media_slug}/#{version.scoped_id}")
            folder_name = "#{root_folder_name}/#{media_slug}/#{media_slug}-#{version.scoped_id}"

            version.artifacts
            |> Stream.map(fn artifact ->
              location = Material.media_version_artifact_location(artifact)
              f_extension = artifact.file_location |> String.split(".") |> List.last("data")
              fname = "#{artifact.type}_#{media_slug}-#{version.scoped_id}.#{f_extension}"
              Logger.debug("Artifact #{fname}: #{location}")
              Zstream.entry("#{folder_name}/#{fname}", HTTPDownload.stream!(location))
            end)
            |> Stream.concat([
              Zstream.entry("#{folder_name}/metadata.json", [Jason.encode!(version)])
            ])
          end)
          |> Stream.concat([
            Zstream.entry("#{root_folder_name}/#{media_slug}/metadata.json", [
              Jason.encode!(media)
            ]),
            Zstream.entry("#{root_folder_name}/#{media_slug}/updates.json", [
              media.updates
              |> Permissions.filter_to_viewable_updates(conn.assigns.current_user)
              |> Jason.encode!()
            ])
          ])
        end),
        [
          Zstream.entry("#{root_folder_name}/project.json", [Jason.encode!(project)])
        ],
        [Zstream.entry("#{root_folder_name}/README.txt", [readme_content])]
      ])
      |> Zstream.zip()

    Logger.debug("Sending file: #{inspect(results)}")

    conn =
      conn
      |> put_resp_content_type("application/zip")
      |> put_resp_header(
        "content-disposition",
        "attachment; filename=\"#{root_folder_name}.zip\""
      )
      |> send_chunked(:ok)

    # Not sure what chunk size to choose
    results
    |> Stream.chunk_every(256)
    |> Enum.reduce_while(conn, fn chn, conn ->
      Logger.debug("Sending chunk of size #{Enum.count(chn)}")

      case chunk(conn, chn) do
        {:ok, conn} -> {:cont, conn}
        # The client is gone, so there's no point in preparing the rest of the export
        {:error, _reason} -> {:halt, conn}
      end
    end)
  end

  def create_backup_codes_export(conn, %{"token" => tok}) do
    with {:ok, %{:uid => uid}} <-
           Phoenix.Token.verify(PlatformWeb.Endpoint, "backup_codes_export", tok, max_age: 3600),
         true <- uid == conn.assigns.current_user.id do
      user = conn.assigns.current_user

      codes =
        user.recovery_codes
        |> Enum.map(&Utils.format_recovery_code(&1))

      path = Temp.path!(suffix: "atlos-backup-codes.txt")
      file = File.open!(path, [:write, :utf8])

      file
      |> IO.write("""
      Atlos Backup Codes

      #{1..length(codes) |> Enum.zip(codes) |> Enum.map(fn {idx, code} -> "#{idx}. #{code}" end) |> Enum.join("\n")}

      (#{user.email})

      - You can only use each code once.
      - Generate more at Account > Manage Account > Multi-factor auth
      - Generated at #{DateTime.utc_now()}
      """)

      :ok = File.close(file)
      send_download(conn, {:file, path}, filename: "atlos-backup-codes.txt")
    else
      _ -> raise PlatformWeb.Errors.Unauthorized, "Token Invalid or Not Found"
    end
  end
end
