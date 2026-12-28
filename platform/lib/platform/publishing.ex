defmodule Platform.Publishing do
  @moduledoc """
  Builds the public copy of a project, for export as a static site.

  This works by copying in what the owner picked, not by stripping out what is
  private. See `Platform.Publishing.PublicSite`.
  """

  import Ecto.Query, warn: false

  alias Platform.Accounts.User
  alias Platform.Material
  alias Platform.Material.Attribute
  alias Platform.Material.Media
  alias Platform.Permissions
  alias Platform.Projects.Project
  alias Platform.Publishing.PublicSite
  alias Platform.Publishing.Settings
  alias Platform.Repo

  # Web archives (:wacz) record whole browsing sessions, and :other could be
  # anything, so neither is published.
  @publishable_artifact_types [:media, :upload, :viewport, :fullpage, :pdf, :direct_file]

  @mention_regex ~r/(?<![\w@.\/])@([A-Za-z0-9_]+)/
  @email_regex ~r/[\w.+-]+@[\w-]+(?:\.[\w-]+)+/

  @doc """
  Builds the public copy of the project.

  Returns `{:error, {:mentions, mentions}}` if any text that would be published
  names an Atlos user. Each mention says where it is, so the owner can fix it.
  """
  def build(
        %Project{} = project,
        %Settings{source_media: source_media} = settings,
        %User{} = user
      )
      when source_media in [:files, :links] do
    if Permissions.can_publish_project?(user, project) do
      {incidents, files} =
        project
        |> publishable_media(settings)
        |> Enum.map(&public_incident(&1, project, settings))
        |> Enum.unzip()

      site = %PublicSite{
        project: %PublicSite.Project{
          name: project.name,
          code: project.code,
          color: project.color,
          description: project.description
        },
        incidents: incidents,
        files: List.flatten(files)
      }

      case find_mentions(site) do
        [] -> {:ok, site}
        mentions -> {:error, {:mentions, mentions}}
      end
    else
      {:error, :unauthorized}
    end
  end

  defp publishable_media(project, settings) do
    # We don't use `Material.query_media/2`, because it loads updates, assignees and members.
    from(m in Media,
      where: m.project_id == ^project.id and not m.deleted,
      order_by: [desc: m.inserted_at, desc: m.id],
      preload: [:versions]
    )
    |> filter_scope(settings)
    |> Repo.all()
    |> Enum.reject(&Enum.member?(&1.attr_restrictions || [], "Hidden"))
    |> Enum.reject(fn media ->
      Enum.member?(media.attr_sensitive || [], "Personal Information Visible") and
        media.id not in settings.personal_information_incident_ids
    end)
  end

  defp filter_scope(query, %Settings{incident_scope: :all}), do: query

  defp filter_scope(query, %Settings{incident_scope: :by_status, statuses: statuses}),
    do: where(query, [m], m.attr_status in ^statuses)

  defp filter_scope(query, %Settings{incident_scope: :selected, incident_ids: ids}),
    do: where(query, [m], m.id in ^ids)

  defp public_incident(%Media{} = media, project, settings) do
    {sources, files} =
      media.versions
      |> Enum.filter(&(&1.visibility == :visible))
      |> Enum.sort_by(& &1.scoped_id)
      |> Enum.map(&{&1, publishable_artifacts(&1, settings)})
      |> Enum.reject(fn {version, artifacts} ->
        is_nil(version.source_url) and artifacts == []
      end)
      |> Enum.with_index(1)
      |> Enum.map(fn {{version, artifacts}, number} ->
        public_source(version, artifacts, number, media.slug)
      end)
      |> Enum.unzip()

    incident = %PublicSite.Incident{
      slug: media.slug,
      display_id: Media.slug_to_display(%{media | project: project}),
      description: media.attr_description,
      graphic: Media.is_graphic(media),
      fields: public_fields(media, project, settings),
      sources: sources
    }

    {incident, files}
  end

  defp publishable_artifacts(_version, %Settings{source_media: :links}), do: []

  defp publishable_artifacts(version, %Settings{source_media: :files}) do
    if version.status == :complete do
      Enum.filter(version.artifacts, &(&1.type in @publishable_artifact_types))
    else
      []
    end
  end

  defp public_source(version, artifacts, number, slug) do
    copies =
      artifacts
      |> Enum.with_index(1)
      |> Enum.map(fn {artifact, index} ->
        copy = %PublicSite.FileCopy{
          artifact_id: artifact.id,
          file_location: artifact.file_location,
          path: "media/#{slug}/#{number}-#{index}#{safe_extension(artifact.file_location)}"
        }

        {%PublicSite.File{path: copy.path, mime_type: artifact.mime_type}, copy}
      end)

    {public_files, file_copies} = Enum.unzip(copies)

    {%PublicSite.Source{number: number, url: version.source_url, files: public_files},
     file_copies}
  end

  defp safe_extension(file_location) do
    extension = file_location |> Path.extname() |> String.downcase()
    if extension =~ ~r/\A\.[a-z0-9]{1,5}\z/, do: extension, else: ""
  end

  defp public_fields(media, project, settings) do
    # `attributes/1` leaves out custom attributes that are disabled or deleted.
    Attribute.attributes(project: project)
    |> Enum.filter(&picked?(&1, settings))
    |> Enum.map(fn attr ->
      %PublicSite.Field{
        id: to_string(attr.name),
        label: attr.label,
        type: attr.type,
        value: media |> Material.get_attribute_value(attr) |> public_value()
      }
    end)
    |> Enum.reject(&(&1.value in [nil, "", []]))
  end

  defp picked?(%Attribute{schema_field: :project_attributes, name: id}, settings),
    do: id in settings.custom_field_ids

  defp picked?(%Attribute{name: name}, settings),
    do: name in settings.core_fields and name in Settings.core_fields()

  defp public_value(%Geo.Point{coordinates: {lon, lat}}), do: %{lat: lat, lon: lon}
  defp public_value(value), do: value

  defp find_mentions(%PublicSite{} = site) do
    candidates =
      for {location, text} <- published_text(site),
          name <- names_in(text),
          do: Map.put(location, :name, name)

    known = known_names(candidates |> Enum.map(& &1.name) |> Enum.uniq())

    candidates
    |> Enum.filter(&MapSet.member?(known, String.downcase(&1.name)))
    |> Enum.uniq()
  end

  defp published_text(site) do
    project_text =
      for {label, text} <- [
            {"Name", site.project.name},
            {"Description", site.project.description}
          ],
          do: {%{incident: nil, field: label}, text}

    incident_text =
      for incident <- site.incidents,
          {label, value} <-
            [{"Description", incident.description}] ++
              Enum.map(incident.fields, &{&1.label, &1.value}) ++
              Enum.map(incident.sources, &{"Source material", &1.url}),
          text <- List.wrap(value),
          do: {%{incident: incident.display_id, field: label}, text}

    Enum.filter(project_text ++ incident_text, fn {_, text} -> is_binary(text) end)
  end

  defp names_in(text) do
    handles = @mention_regex |> Regex.scan(text, capture: :all_but_first) |> List.flatten()
    emails = @email_regex |> Regex.scan(text) |> List.flatten()
    handles ++ emails
  end

  # Text can quote handles from other platforms, so only Atlos users count.
  defp known_names([]), do: MapSet.new()

  defp known_names(names) do
    from(u in User,
      where: u.username in ^names or u.email in ^names,
      select: [u.username, u.email]
    )
    |> Repo.all()
    |> List.flatten()
    |> MapSet.new(&String.downcase/1)
  end
end
