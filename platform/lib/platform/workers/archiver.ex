defmodule Platform.Workers.Archiver do
  alias Platform.Material
  alias Platform.Material.MediaVersion
  alias Platform.Auditor
  alias Platform.Uploads
  alias Platform.Projects

  require Logger

  use Oban.Worker,
    queue: :media_archival,
    priority: 3

  # Must be longer than the time limits in `archive.py` combined
  @script_timeout_seconds 12 * 60

  defp download_file(from_url, into_file) do
    {_, 0} =
      System.cmd(
        "curl",
        [
          "-L",
          from_url,
          "-o",
          into_file
        ],
        into: IO.stream()
      )
  end

  # Runs `archive.py`, and returns the metadata it wrote. It limits how long each of its steps takes, and
  # saves its results after each one. In case it gets stuck anyway, `timeout` kills it and the processes it
  # started, and we use whatever it saved until then.
  defp run_archive_script(out_dir, args) do
    metadata_file = Path.join(out_dir, "metadata.json")
    File.rm(metadata_file)

    {_, status} =
      System.cmd(
        "env",
        [
          "-i",
          "HOME=#{System.get_env("HOME")}",
          "PATH=#{System.get_env("PATH")}",
          "USER=#{System.get_env("USER")}",
          "LANG=#{System.get_env("LANG")}",
          "LC_CTYPE=#{System.get_env("LANG")}",
          "timeout",
          "--kill-after=10",
          "#{@script_timeout_seconds}",
          "poetry",
          "run",
          "python",
          "archive.py",
          "--out",
          out_dir,
          "--auto-archiver-config",
          "auto_archiver_config.yaml"
        ] ++ args,
        cd: System.get_env("UTILS_DIR", "utils")
      )

    case File.read(metadata_file) do
      {:ok, contents} ->
        if status != 0 do
          Logger.warning("The archive script exited with status #{status}; using what it saved.")
        end

        Jason.decode!(contents)

      {:error, _} ->
        raise "The archive script exited with status #{status} without saving anything"
    end
  end

  # We can't make thumbnails of some files, such as damaged images and videos of less than a second. That
  # shouldn't keep us from storing the file itself.
  defp store_artifact(path, id) do
    with {:error, error} <- Uploads.MediaVersionArtifact.store({path, %{id: id}}) do
      Logger.warning("Storing #{id} without a thumbnail, because of: #{inspect(error)}")
      Uploads.MediaVersionArtifact.store({path, %{id: id, skip_thumbnail: true}})
    end
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"media_version_id" => id} = args}) do
    is_rearchive_request = Map.get(args, "rearchive", false)

    Logger.info("Archiving media version #{id}...")
    version = Material.get_media_version!(id)
    project = Projects.get_project!(version.media.project_id)

    %MediaVersion{status: status, media_id: media_id} = version

    if (status == :pending or is_rearchive_request) and
         not (version.upload_type == :direct and not project.source_material_archival_enabled) do
      Logger.info("Archiving media version #{id}... (got media #{media_id})")

      hide_version_on_failure = Map.get(args, "hide_version_on_failure", false)

      # Cleanup any existing tempfiles. (The worker is a long-running task.)
      # In case we haven't already
      Temp.track!()
      Temp.cleanup()

      result =
        try do
          # Submit to the Internet Archive for archival
          Material.submit_for_external_archival(version)

          # Archive the page, and download the media from it
          temp_dir = Temp.mkdir!()

          # Download the media data
          case version.upload_type do
            :direct ->
              metadata = run_archive_script(temp_dir, ["--url", version.source_url])

              # Upload the artifacts
              artifacts =
                Enum.map(metadata["artifacts"], fn artifact ->
                  id = Ecto.UUID.generate()
                  loc = Path.join(temp_dir, artifact["file"])

                  {:ok, remote_path} = store_artifact(loc, id)

                  %{size: size} = File.stat!(loc)

                  # If the file is bigger than 5GB, we don't want to store it
                  if size > 5 * 1024 * 1024 * 1024 do
                    :skip
                  else
                    %{
                      id: id,
                      file_location: remote_path,
                      file_hash_sha256: artifact["sha256"],
                      file_size: size,
                      mime_type: MIME.from_path(artifact["file"]),
                      perceptual_hashes: %{
                        "computed" => Map.get(artifact, "perceptual_hashes", [])
                      },
                      type: String.to_existing_atom(artifact["kind"])
                    }
                  end
                end)
                |> Enum.filter(&(&1 != :skip))

              {:ok, version} =
                Platform.Repo.transaction(fn ->
                  # Combine the old metadata and the new metadata (we don't want to override!)
                  # TODO: Move these into their own internal namespace
                  combined_metadata =
                    Map.merge(version.metadata || %{}, %{
                      auto_archive_successful:
                        Map.get(metadata, "auto_archive_successful", false),
                      crawl_successful: Map.get(metadata, "crawl_successful", false),
                      page_info: Map.get(metadata, "page_info"),
                      content_info: Map.get(metadata, "content_info"),
                      is_likely_authwalled: Map.get(metadata, "is_likely_authwalled", false)
                    })

                  # Update the media version. If we got nothing, the `rescue` below sets its status.
                  version_map = %{
                    status: if(Enum.empty?(artifacts), do: version.status, else: :complete),
                    # Append the artifacts; some may already exist
                    artifacts:
                      Enum.map(version.artifacts || [], &Map.from_struct(&1)) ++ artifacts,
                    metadata: combined_metadata
                  }

                  {:ok, version} = Material.update_media_version(version, version_map)

                  version
                end)

              if Enum.empty?(artifacts) do
                raise "Nothing could be archived"
              end

              version

            :user_provided ->
              new_artifacts =
                Enum.map(version.artifacts, fn artifact ->
                  file_out_loc = Path.join(temp_dir, artifact.file_location)

                  # Download the media
                  download_file(
                    Material.media_version_artifact_location(artifact),
                    file_out_loc
                  )

                  metadata = run_archive_script(temp_dir, ["--file", file_out_loc])

                  %{size: size} = File.stat!(file_out_loc)

                  data =
                    Map.get(metadata, "artifacts", [])
                    |> Enum.find(&(&1["sha256"] == artifact.file_hash_sha256))

                  %{
                    id: artifact.id,
                    file_location: artifact.file_location,
                    file_hash_sha256: artifact.file_hash_sha256,
                    file_size: size,
                    mime_type: MIME.from_path(file_out_loc),
                    perceptual_hashes: %{
                      "computed" => Map.get(data, "perceptual_hashes", [])
                    },
                    type: artifact.type
                  }
                end)

              # Now jump into a transaction, get a refreshed copy of the metadata, and merge it with the new artifacts
              {:ok, version} =
                Platform.Repo.transaction(fn ->
                  version = Material.get_media_version!(id)

                  # Combine the old metadata and the new metadata (we don't want to override!)
                  new_artifacts =
                    (new_artifacts ++ Enum.map(version.artifacts, &Map.from_struct(&1)))
                    |> Enum.uniq_by(& &1.id)

                  version_map = %{
                    status: :complete,
                    artifacts: new_artifacts
                  }

                  {:ok, version} = Material.update_media_version(version, version_map)

                  version
                end)

              version
          end

          # Track event
          Auditor.log(:archive_success, %{
            media_id: media_id,
            source_url: version.source_url,
            media_version: version
          })

          # Schedule duplicate detection
          Platform.Workers.DuplicateDetector.new(%{
            "media_version_id" => id
          })
          |> Oban.insert!()

          {:ok, version}
        rescue
          val ->
            # Some error happened! Log it and update the media version appropriately.
            Logger.error("Unable to automatically archive media: " <> inspect(val))
            Logger.error(Exception.format_stacktrace())

            Auditor.log(:archive_failed, %{error: inspect(val), version: version})

            # If this is a rearchive request, we don't want to update the media version's status
            # unless it's marked as pending (in which case we should mark it as errored).
            if not is_rearchive_request or version.status == :pending do
              # Update the media version.
              version_map = %{
                status: :error
              }

              # If we're supposed to hide versions on failure, we do so here.
              new_version_map =
                if hide_version_on_failure && version.visibility == :visible do
                  Map.put(version_map, :visibility, :hidden)
                else
                  version_map
                end

              # Actually update the media version
              {:ok, new_version} = Material.update_media_version(version, new_version_map)

              {:ok, new_version}
            else
              Logger.info(
                "Not updating media version (even though we failed) #{id} because this is a rearchive request."
              )

              {:ok, version}
            end
        end

      # Push update to viewers
      Material.broadcast_media_updated(media_id)

      # Cleanup any known tempfiles
      Temp.cleanup()

      # Cleanup tempfiles older than five minutes (we have to be extremely aggressive here because we're using Chrome and other external tools to do much of our archival)
      # We cleanup using the `tmpreaper` utility (https://manpages.ubuntu.com/manpages/bionic/man8/tmpreaper.8.html)
      {_, 0} =
        System.cmd(
          "tmpreaper",
          [
            "-m",
            "5m",
            "/tmp"
          ]
        )

      result
    else
      Logger.info(
        "Media version #{id} is not pending and this is not a rearchive request, or archival is disabled for this project. Skipping."
      )

      # Mark as not needing archival
      if version.status == :pending do
        version_map = %{
          status: :complete
        }

        {:ok, _} = Material.update_media_version(version, version_map)
      end

      {:ok, version}
    end
  end
end
