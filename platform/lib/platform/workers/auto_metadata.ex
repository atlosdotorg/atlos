defmodule Platform.Workers.AutoMetadata do
  alias Platform.Material
  alias Platform.Projects.Project
  alias Platform.Repo

  import Ecto.Query

  require Logger
  use Memoize

  use Oban.Worker,
    queue: :auto_metadata,
    priority: 3

  defmemo reverse_geocode(lat, lon, opts \\ []), expires_in: 60 * 1000 do
    with {:ok, status, _headers, body} when status in 200..299 <-
           :hackney.get(
             "https://nominatim.openstreetmap.org/reverse?#{URI.encode_query(lat: lat, lon: lon, format: "json")}",
             [
               {"Accept-Language", Keyword.get(opts, :language)}
             ],
             [],
             [:with_body]
           ),
         {:ok, data} <- Jason.decode(body),
         %{
           "licence" => license,
           "osm_id" => osm_id,
           "address" => address,
           "display_name" => display_name
         } <- data do
      %{
        attribution: license,
        osm_id: osm_id,
        address: address,
        formatted_address: display_name
      }
    else
      _ -> nil
    end
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"media_id" => id} = _args} = job) do
    # Must be loaded before the media, so that we don't drop jobs for edits that we don't see
    redundant_job_ids = pending_job_ids(job)

    # We only need the code of the project, which can have hundreds of attribute definitions
    project_query = from(p in Project, select: struct(p, [:id, :code]))

    media = Repo.get!(Material.Media, id) |> Repo.preload([:versions, project: project_query])

    Logger.info("Updating metadata for #{media.slug}.")

    geocoding =
      try do
        with %Geo.Point{coordinates: {lon, lat}} <- media.attr_geolocation do
          %{
            english: reverse_geocode(lat, lon, language: "en"),
            base: reverse_geocode(lat, lon)
          }
        else
          _ ->
            nil
        end
      rescue
        err ->
          Logger.error("Encountered error while geocoding: #{err}")
          nil
      end

    metadata = %{
      time_generated: DateTime.utc_now() |> DateTime.to_iso8601(),
      geocoding: geocoding,
      displayed_slug: Platform.Material.Media.slug_to_display(media),
      project_code: (media.project || %{code: nil}).code,
      source_urls:
        Enum.map(
          media.versions |> Enum.filter(&(&1.visibility == :visible)),
          & &1.source_url
        ),
      artifacts:
        Enum.map(media.versions, fn version ->
          %{
            perceptual_hashes:
              Enum.map(version.artifacts, fn artifact ->
                %{
                  perceptual_hashes: artifact.perceptual_hashes
                }
              end),
            page_title: Material.get_media_version_title(version)
          }
        end)
    }

    # Most edits don't affect the metadata, and writing it is expensive, since doing so also
    # rebuilds the media's search indices.
    if has_changed?(media.auto_metadata, metadata) do
      Material.update_media_auto_metadata(media, metadata)
      Logger.info("Updated metadata for #{media.slug}!")
    else
      Logger.info("Metadata for #{media.slug} is already up to date.")
    end

    delete_pending_jobs(redundant_job_ids)

    :ok
  end

  defp has_changed?(existing, metadata) do
    # Compare the metadata as it would be read back from the database, i.e., with string keys
    new = metadata |> Jason.encode!() |> Jason.decode!()

    Map.delete(existing || %{}, "time_generated") != Map.delete(new, "time_generated")
  end

  # Every edit schedules a job, so many jobs for the same media can be waiting (e.g., after copying an
  # incident, which sets each attribute separately). Running any one of them is enough.
  #
  # We don't use Oban's unique jobs because some callers schedule this job in a transaction: a job
  # that was already waiting could then run before the caller's changes are committed.
  defp pending_job_ids(%Oban.Job{id: nil}), do: []

  defp pending_job_ids(%Oban.Job{id: job_id, args: %{"media_id" => media_id}}) do
    pending_jobs()
    |> where([j], j.id != ^job_id and j.worker == ^Oban.Worker.to_string(__MODULE__))
    |> where([j], fragment("? @> ?", j.args, ^%{"media_id" => media_id}))
    |> select([j], j.id)
    |> Repo.all()
  end

  defp delete_pending_jobs([]), do: :ok

  defp delete_pending_jobs(ids) do
    # Jobs may have started in the meantime, in which case we leave them alone
    pending_jobs() |> where([j], j.id in ^ids) |> Repo.delete_all()
    :ok
  end

  defp pending_jobs(),
    do: where(Oban.Job, [j], j.state in ["available", "scheduled", "retryable"])
end
