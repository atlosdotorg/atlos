defmodule Platform.Exports.Archive do
  @moduledoc """
  Creates ZIP files that contain everything in a project, including media.
  """

  alias Platform.Accounts.User
  alias Platform.Material
  alias Platform.Material.Media
  alias Platform.Permissions
  alias Platform.Projects.Project
  alias PlatformWeb.HTTPDownload

  defmodule Uncompressed do
    @moduledoc false
    # Images and videos are compressed already, so compressing them again takes long, and saves nothing.
    #
    # This still uses the format of compressed files, rather than `Zstream.Coder.Stored`. Not every
    # program can open archives with uncompressed files whose size wasn't known when we started.
    @behaviour Zstream.Coder

    def init(_opts) do
      z = :zlib.open()
      :ok = :zlib.deflateInit(z, :none, :deflated, -15, 8, :default)
      z
    end

    defdelegate encode(chunk, z), to: Zstream.Coder.Deflate
    defdelegate close(z), to: Zstream.Coder.Deflate
    defdelegate compression_method(), to: Zstream.Coder.Deflate
  end

  # Regular ZIP files can't be larger than 4 GB or contain more than 65,535 files. Larger ones need a newer
  # format, which some (old) programs can't open, so we only use it if we might exceed those limits.
  @zip64_size 3 * 1024 * 1024 * 1024
  @zip64_files 60_000

  # How much of a file we read into memory at once
  @chunk_size 256 * 1024

  @doc """
  Returns a stream of the contents of the archive.

  `media_ids` are the incidents to include. `on_progress` is called with the current `incidents_done` and
  `missing_files` as we make progress. Files that don't exist anymore are listed in the archive.
  """
  def stream(
        media_ids,
        %Project{} = project,
        %User{} = user,
        on_progress \\ fn _ -> :ok end
      ) do
    root = "atlos-export-#{Date.utc_today()}"
    path = Temp.path!(prefix: "atlos-export")
    # The files that we couldn't retrieve. Deleted when this process ends.
    missing = :ets.new(:missing, [:ordered_set])
    retrieved = :counters.new(1, [])

    download = fn artifact, name ->
      result = download(artifact, path)

      if result == :ok,
        do: :counters.add(retrieved, 1, 1),
        else: :ets.insert(missing, {:ets.info(missing, :size), name, result})

      result
    end

    incidents =
      media_ids
      |> Material.stream_media_by_ids(for_user: user)
      # In case an incident was moved to another project just now
      |> Stream.filter(&(&1.project_id == project.id))
      |> Stream.chunk_every(100)
      |> Stream.flat_map(&Material.preencode_projects/1)
      |> Stream.with_index()
      |> Stream.flat_map(fn {media, index} ->
        on_progress.(%{incidents_done: index, missing_files: :ets.info(missing, :size)})
        incident_entries(media, root, user, path, download)
      end)

    Stream.concat([
      [
        Zstream.entry("#{root}/README.txt", [readme(project)]),
        Zstream.entry("#{root}/project.json", [Jason.encode!(project)])
      ],
      incidents,
      # Evaluated last, when we know what's missing
      Stream.flat_map([:missing], fn _ ->
        files = :ets.tab2list(missing)
        on_progress.(%{missing_files: length(files)})

        cond do
          files == [] ->
            []

          # Then the problem is probably with our access, rather than with the files
          :counters.get(retrieved, 1) == 0 and Enum.any?(files, &match?({_, _, :refused}, &1)) ->
            raise "Could not access any files"

          true ->
            names = Enum.map(files, fn {_, name, _} -> name end)
            [Zstream.entry("#{root}/MISSING.txt", [missing_files(names)])]
        end
      end)
    ])
    |> Zstream.zip(zip64: zip64?(media_ids))
    |> Stream.transform(fn -> nil end, &{[&1], &2}, fn _ -> File.rm(path) end)
  end

  defp download(artifact, path) do
    with url when not is_nil(url) <- Material.media_version_artifact_location(artifact),
         :ok <- HTTPDownload.to_file(url, path) do
      :ok
    else
      nil ->
        :missing

      {:error, {:status, code}} when code in [404, 410] ->
        :missing

      # S3 also responds with this if a file doesn't exist and we aren't allowed to know that
      {:error, {:status, code}} when code in 400..499 and code not in [408, 429] ->
        :refused

      {:error, reason} ->
        # If it's our own storage, it should work again soon. Other sites might be gone for good.
        if String.starts_with?(artifact.file_location, "https://"),
          do: :missing,
          else: raise("Could not retrieve a file: #{inspect(reason)}")
    end
  end

  defp incident_entries(media, root, user, path, download) do
    slug = Media.slug_to_display(media)
    folder = "#{root}/#{slug}"

    versions =
      media.versions
      # Permission checks need the version's media, and would otherwise load it separately
      |> Stream.map(&%{&1 | media: media})
      |> Stream.filter(&Permissions.can_view_media_version?(user, &1))
      |> Stream.flat_map(&version_entries(&1, slug, folder, path, download))

    updates = media.updates |> Permissions.filter_to_viewable_updates(user)

    Stream.concat(versions, [
      Zstream.entry("#{folder}/metadata.json", [Jason.encode!(media)]),
      Zstream.entry("#{folder}/updates.json", [Jason.encode!(updates)])
    ])
  end

  defp version_entries(version, slug, folder, path, download) do
    folder = "#{folder}/#{slug}-#{version.scoped_id}"

    version.artifacts
    |> Stream.flat_map(fn artifact ->
      extension = (artifact.file_location || "") |> String.split(".") |> List.last()
      name = "#{folder}/#{artifact.type}_#{slug}-#{version.scoped_id}.#{extension}"

      # We download each file before adding it, so that we can try again if we're interrupted. One missing
      # file shouldn't prevent people from exporting everything else.
      case download.(artifact, name) do
        :ok -> [Zstream.entry(name, File.stream!(path, [], @chunk_size), coder: Uncompressed)]
        _ -> []
      end
    end)
    |> Stream.concat([Zstream.entry("#{folder}/metadata.json", [Jason.encode!(version)])])
  end

  defp zip64?(media_ids) do
    %{versions: versions, files: files, bytes: bytes, unknown_sizes: unknown_sizes} =
      Material.count_artifacts(media_ids)

    # Each piece of source material also has a file with metadata, and each incident has two
    files + versions + length(media_ids) * 2 > @zip64_files or bytes > @zip64_size or
      unknown_sizes > 0
  end

  defp missing_files(names) do
    """
    The following files could not be retrieved when this export was created. Their metadata is included. If this is unexpected, please try exporting your project again, or contact us.

    #{Enum.join(names, "\n")}
    """
  end

  defp readme(project) do
    """
    This folder contains a comprehensive copy of the project "#{project.name}" and contains several different types of files and folders. This folder is organized as follows:

    - project.json includes general information about the project, including its name, description, and code; its attributes, their descriptions, types, and values; and whether or not the project is archived.
    - Each folder contains a single incident's data, which contains a metadata.json file, an updates.json file, and folders for each piece of source material.
    - The incident-level metadata.json file contains information about the incident's source material, including each file's hashes.
    - The incident-level updates.json file is a log of each update made to an incident, including who changed what data at what time.
    - Each piece of source material has a folder which contains visual media and a metadata.json file.
    - The source material-level metadata.json file contains information about the source material, including its hashes and source URL.
    - If any files could not be retrieved, they are listed in MISSING.txt.
    """
  end
end
