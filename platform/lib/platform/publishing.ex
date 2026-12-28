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
  alias Platform.Publishing.FileCleaner
  alias Platform.Publishing.PublicSite
  alias Platform.Publishing.Settings
  alias Platform.Repo
  alias Platform.Uploads.SiteImage

  # In the order they are shown. Web archives (:wacz) record whole browsing
  # sessions, and :other could be anything, so neither is published.
  @publishable_artifact_types [:media, :upload, :direct_file, :viewport, :fullpage, :pdf]

  @mention_regex ~r/(?<![\w@.\/])@([A-Za-z0-9_]+)/
  @email_regex ~r/[\w.+-]+@[\w-]+(?:\.[\w-]+)+/

  @doc """
  The project's publishing settings, or the defaults if there are none yet.
  """
  def get_settings(%Project{publishing_settings: settings}), do: settings || %Settings{}

  def change_settings(%Project{} = project, attrs \\ %{}),
    do: project |> get_settings() |> Settings.changeset(attrs)

  @doc """
  Saves the project's publishing settings. Only owners can.
  """
  def save_settings(%Project{} = project, attrs, %User{} = user) do
    if Permissions.can_publish_project?(user, project) do
      with {:ok, settings} <-
             project |> change_settings(attrs) |> Ecto.Changeset.apply_action(:update) do
        # Written as a whole, so that saved settings are always ones that passed
        # validation together.
        project
        |> Ecto.Changeset.change()
        |> Ecto.Changeset.put_embed(:publishing_settings, Map.from_struct(settings))
        |> Repo.update()
      end
    else
      {:error, :unauthorized}
    end
  end

  @doc """
  Makes the image at `path` the logo or header of the project's site. Only a clean
  copy is kept, without hidden details such as where a photo was taken.

  Returns `{:ok, project}`, or `{:error, :unreadable}` if it isn't an image we can clean.
  """
  def save_header_image(%Project{} = project, path, %User{} = user) do
    if Permissions.can_publish_project?(user, project) do
      dir = Path.join(System.tmp_dir!(), "atlos-header-#{Ecto.UUID.generate()}")
      File.mkdir_p!(dir)

      try do
        # A new name each time, so that browsers never show the previous image
        with {:ok, clean} <- FileCleaner.header_image(path, dir, Ecto.UUID.generate()),
             {:ok, name} <- SiteImage.store({clean, project}) do
          put_header_image(project, name)
        else
          _ -> {:error, :unreadable}
        end
      after
        File.rm_rf!(dir)
      end
    else
      {:error, :unauthorized}
    end
  end

  @doc "Takes the logo or header image away again."
  def remove_header_image(%Project{} = project, %User{} = user) do
    if Permissions.can_publish_project?(user, project),
      do: put_header_image(project, nil),
      else: {:error, :unauthorized}
  end

  defp put_header_image(project, name) do
    settings = get_settings(project)

    with {:ok, updated} <-
           project
           |> Ecto.Changeset.change()
           |> Ecto.Changeset.put_embed(
             :publishing_settings,
             settings |> Map.from_struct() |> Map.put(:header_image, name)
           )
           |> Repo.update() do
      if settings.header_image, do: SiteImage.delete({settings.header_image, project})
      {:ok, updated}
    end
  end

  @doc "Where the image goes on the site, or nil if there is none."
  def header_path(%Settings{header_image: nil}), do: nil
  def header_path(%Settings{header_image: name}), do: "header/#{name}"

  @doc "Where the image is stored, or nil if there is none."
  def header_url(%Project{} = project, %Settings{header_image: name}) do
    if name,
      do: SiteImage.url({name, project}, :original, signed: true, expires_in: 60 * 60 * 6)
  end

  @doc """
  Builds the public copy of the project.

  Returns `{:error, {:mentions, mentions}}` if any text that would be published
  names an Atlos user. Each mention says where it is, so the owner can fix it.

  With `only: slug`, builds a site with just that incident, if it is one that
  would be published.
  """
  def build(project, settings, user, opts \\ [])

  def build(%Project{} = project, %Settings{} = settings, %User{} = user, opts) do
    cond do
      not Permissions.can_publish_project?(user, project) ->
        {:error, :unauthorized}

      not Settings.complete?(settings) ->
        {:error, :incomplete}

      true ->
        site = build_site(project, settings, publishable_media(project, settings, opts))

        case find_mentions(site) do
          [] -> {:ok, site}
          mentions -> {:error, {:mentions, mentions}}
        end
    end
  end

  @doc """
  Everything the owner should know before publishing: how much would be
  published, what is left out, and what stands in the way.

  This is for the owner only. It includes private information.
  """
  def check(%Project{} = project, %Settings{} = settings, %User{} = user) do
    if Permissions.can_publish_project?(user, project) do
      {publishable, personal} =
        project
        |> visible_media(settings)
        |> Enum.split_with(&publishable?(&1, settings))

      site = build_site(project, settings, publishable)

      {:ok,
       %{
         incidents: length(site.incidents),
         status_counts: status_counts(project, settings),
         examples: examples(publishable, project),
         first_slug: List.first(site.incidents, %{slug: nil}).slug,
         files: length(site.files),
         left_out: site.left_out,
         mentions: find_mentions(site),
         # Every incident showing personal information that the scope covers,
         # whether or not it has been added
         personal_information:
           (personal ++ Enum.filter(publishable, &personal_information?/1))
           |> Enum.sort_by(& &1.inserted_at, {:desc, NaiveDateTime})
           |> Enum.map(&summary(&1, project)),
         misleading:
           publishable
           |> Enum.filter(&("Deceptive or Misleading" in (&1.attr_sensitive || [])))
           |> Enum.map(&summary(&1, project))
       }}
    else
      {:error, :unauthorized}
    end
  end

  # How many incidents of each status would be published if it were chosen
  defp status_counts(project, settings) do
    from(m in Media,
      where: m.project_id == ^project.id and not m.deleted,
      select: struct(m, [:id, :attr_status, :attr_restrictions, :attr_sensitive])
    )
    |> Repo.all()
    |> Enum.filter(&(not hidden?(&1) and publishable?(&1, settings)))
    |> Enum.frequencies_by(& &1.attr_status)
  end

  # What each field that could be published holds, from the first incident that has
  # it, so that the owner can see what they are choosing
  defp examples(media, project) do
    for attr <- Attribute.attributes(project: project),
        offered?(attr),
        value = Enum.find_value(media, &filled_in_value(&1, attr)),
        into: %{},
        do: {to_string(attr.name), value}
  end

  @doc """
  The fields an owner can pick from, in the project's own attribute groups. Fields
  that are in no group come first, under a group with no name.
  """
  def list_field_groups(%Project{} = project) do
    fields =
      [project: project]
      |> Attribute.attributes()
      |> Enum.filter(&offered?/1)
      |> Enum.sort_by(&(&1.schema_field == :project_attributes))

    labels = Map.new(fields, &{to_string(&1.name), &1.label})

    group_of =
      for group <- project.attribute_groups, id <- group.member_ids, into: %{}, do: {id, group.id}

    grouped =
      Enum.group_by(
        fields,
        # A field that adds to another one goes wherever that one is
        &Map.get(group_of, to_string((&1.is_decorator && &1.parent) || &1.name)),
        fn attr ->
          parent = attr.is_decorator && labels[to_string(attr.parent)]

          %{
            id: to_string(attr.name),
            custom: attr.schema_field == :project_attributes,
            label: if(parent, do: "#{parent}: #{attr.label}", else: attr.label)
          }
        end
      )

    for group <- [%{id: nil, name: nil} | project.attribute_groups],
        fields = grouped[group.id],
        do: %{id: group.id || "ungrouped", name: group.name, fields: fields}
  end

  @doc """
  The incidents an owner can pick from when choosing one by one.
  """
  def list_choices(%Project{} = project, %User{} = user) do
    if Permissions.can_publish_project?(user, project) do
      project
      |> visible_media(%Settings{incident_scope: :all})
      |> Enum.map(&summary(&1, project))
    else
      []
    end
  end

  defp summary(media, project) do
    %{
      id: media.id,
      display_id: Media.slug_to_display(%{media | project: project}),
      description: media.attr_description,
      status: media.attr_status
    }
  end

  defp build_site(project, settings, media) do
    {incidents, files, left_out} =
      media
      |> Enum.map(&public_incident(&1, project, settings))
      |> unzip3()

    %PublicSite{
      project: %PublicSite.Project{
        name: project.name,
        code: project.code,
        color: project.color,
        description: project.description
      },
      page: %PublicSite.Page{
        intro:
          if(settings.intro_enabled,
            do: %{headline: settings.intro_headline || "", text: settings.intro_text || ""}
          ),
        header_image:
          if(path = header_path(settings), do: %{path: path, style: settings.header_style}),
        corrections_contact: settings.corrections_contact || "",
        map_provider: settings.map_provider,
        map_style_url: if(settings.map_provider == :custom, do: settings.map_style_url),
        published_on: Date.utc_today()
      },
      incidents: incidents,
      files: List.flatten(files),
      header_url: header_url(project, settings),
      left_out: List.flatten(left_out)
    }
  end

  defp unzip3(list) do
    {Enum.map(list, &elem(&1, 0)), Enum.map(list, &elem(&1, 1)), Enum.map(list, &elem(&1, 2))}
  end

  defp publishable_media(project, settings, opts) do
    project
    |> visible_media(settings, opts)
    |> Enum.filter(&publishable?(&1, settings))
  end

  defp visible_media(project, settings, opts \\ []) do
    # We don't use `Material.query_media/2`, because it loads updates, assignees and members.
    from(m in Media,
      where: m.project_id == ^project.id and not m.deleted,
      order_by: [desc: m.inserted_at, desc: m.id],
      preload: [:versions]
    )
    |> filter_scope(settings)
    |> filter_slug(Keyword.get(opts, :only))
    |> Repo.all()
    |> Enum.reject(&hidden?/1)
  end

  defp hidden?(media), do: "Hidden" in (media.attr_restrictions || [])

  defp publishable?(media, settings),
    do: not personal_information?(media) or picked_personal?(media, settings)

  defp personal_information?(media),
    do: "Personal Information Visible" in (media.attr_sensitive || [])

  defp picked_personal?(media, settings),
    do: media.id in settings.personal_information_incident_ids

  defp filter_slug(query, nil), do: query
  defp filter_slug(query, slug), do: where(query, [m], m.slug == ^slug)

  defp filter_scope(query, %Settings{incident_scope: :all}), do: query

  defp filter_scope(query, %Settings{incident_scope: :by_status, statuses: statuses}),
    do: where(query, [m], m.attr_status in ^statuses)

  defp filter_scope(query, %Settings{incident_scope: :selected, incident_ids: ids}),
    do: where(query, [m], m.id in ^ids)

  defp public_incident(%Media{} = media, project, settings) do
    display_id = Media.slug_to_display(%{media | project: project})

    prepared =
      media.versions
      |> Enum.filter(&(&1.visibility == :visible))
      |> Enum.sort_by(& &1.scoped_id)
      |> Enum.map(fn version ->
        {publishable, refused} =
          version
          |> chosen_artifacts(settings)
          |> Enum.map(&{&1, artifact_kind(&1)})
          |> Enum.split_with(fn {_, kind} -> is_atom(kind) end)

        {version, publishable, refused}
      end)

    {sources, files} =
      prepared
      |> Enum.reject(fn {version, artifacts, _} ->
        is_nil(version.source_url) and artifacts == []
      end)
      |> Enum.with_index(1)
      |> Enum.map(fn {{version, artifacts, _}, number} ->
        public_source(version, artifacts, number, media.slug)
      end)
      |> Enum.unzip()

    left_out =
      for {_, _, refused} <- prepared,
          {_artifact, {:refused, reason}} <- refused,
          do: %{incident: display_id, reason: reason}

    incident = %PublicSite.Incident{
      slug: media.slug,
      display_id: display_id,
      description: media.attr_description,
      graphic: Media.is_graphic(media),
      fields: public_fields(media, project, settings),
      sources: sources
    }

    {incident, files, left_out}
  end

  defp chosen_artifacts(%{status: :complete} = version, %Settings{source_media: :files}) do
    version.artifacts
    |> Enum.filter(&(&1.type in @publishable_artifact_types))
    |> Enum.sort_by(&Enum.find_index(@publishable_artifact_types, fn type -> type == &1.type end))
  end

  defp chosen_artifacts(_version, _settings), do: []

  # What kind of file this is on the site, or why it can't be there. Files are
  # only published if we know how to remove hidden details from them, such as
  # where a photo was taken; see `Platform.Publishing.FileCleaner`.
  defp artifact_kind(artifact) do
    mime_type = artifact.mime_type || ""

    cond do
      mime_type == "image/svg+xml" -> {:refused, :file_type}
      String.starts_with?(mime_type, "image/") -> :image
      String.starts_with?(mime_type, "video/") -> :video
      String.starts_with?(mime_type, "audio/") -> :audio
      # Atlos made these, or found them on the public web
      mime_type == "application/pdf" and artifact.type in [:pdf, :direct_file] -> :document
      # Someone's own document can name its author, and we can't remove that
      mime_type == "application/pdf" -> {:refused, :uploaded_document}
      true -> {:refused, :file_type}
    end
  end

  defp public_source(version, artifacts, number, slug) do
    {public_files, file_copies} =
      artifacts
      |> Enum.with_index(1)
      |> Enum.map(fn {{artifact, kind}, index} ->
        base = "media/#{slug}/#{number}-#{index}"

        public = %PublicSite.File{
          path: base <> FileCleaner.extension(kind, artifact.mime_type),
          thumbnail: if(kind in [:image, :video], do: base <> "-small.jpg"),
          kind: kind
        }

        copy = %PublicSite.FileCopy{
          artifact_id: artifact.id,
          file_location: artifact.file_location,
          path: public.path,
          thumbnail: public.thumbnail,
          kind: kind
        }

        {public, copy}
      end)
      |> Enum.unzip()

    {%PublicSite.Source{number: number, url: version.source_url, files: public_files},
     file_copies}
  end

  defp public_fields(media, project, settings) do
    # `attributes/1` leaves out custom attributes that are disabled or deleted.
    Attribute.attributes(project: project)
    |> Enum.filter(&picked?(&1, settings))
    |> Enum.with_index()
    |> Enum.map(fn {attr, position} ->
      %PublicSite.Field{
        id: to_string(attr.name),
        label: attr.label,
        type: attr.type,
        value: filled_in_value(media, attr),
        position: position
      }
    end)
    |> Enum.reject(&is_nil(&1.value))
  end

  defp filled_in_value(media, attr) do
    value = media |> Material.get_attribute_value(attr) |> public_value()
    if value in ["", []], do: nil, else: value
  end

  defp offered?(%Attribute{schema_field: :project_attributes}), do: true
  defp offered?(%Attribute{name: name}), do: name in Settings.core_fields()

  defp picked?(%Attribute{schema_field: :project_attributes, name: id}, settings),
    do: id in settings.custom_field_ids

  defp picked?(%Attribute{name: name}, settings),
    do: name in settings.core_fields and name in Settings.core_fields()

  defp public_value(%Geo.Point{coordinates: {lon, lat}}), do: %{lat: lat, lon: lon}

  # Dates in custom fields are stored as the text of a form's three inputs
  defp public_value(%{"day" => day, "month" => month, "year" => year}) do
    with {year, ""} <- Integer.parse(year),
         {month, ""} <- Integer.parse(month),
         {day, ""} <- Integer.parse(day),
         {:ok, date} <- Date.new(year, month, day) do
      date
    else
      _ -> nil
    end
  end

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
            {"Description", site.project.description},
            {"Intro headline", site.page.intro && site.page.intro.headline},
            {"Intro text", site.page.intro && site.page.intro.text}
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
