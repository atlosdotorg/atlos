defmodule Platform.Workers.DuplicateDetector do
  import Ecto.Query

  alias Platform.Material
  alias Platform.Material.{Media, MediaVersion}
  alias Platform.Repo

  @hamming_threshold 15

  require Logger

  use Oban.Worker,
    queue: :duplicate_detection,
    priority: 3

  def get_hashes(media_version) do
    Enum.map(media_version.artifacts, fn artifact ->
      (artifact.perceptual_hashes || %{})
      |> Map.get("computed", [])
      |> Enum.map(fn %{"hash" => hash} -> hash end)
    end)
    |> List.flatten()
  end

  def hamming_distance(hash1, hash2) do
    # Calculates the hamming distance between the base64 encodings of two perceptual hashes.
    with {:ok, binary1} <- Base.decode64(hash1),
         {:ok, binary2} <- Base.decode64(hash2) do
      Logger.debug("Calculating the hamming distance between #{hash1} and #{hash2}")

      if byte_size(binary1) == byte_size(binary2) do
        dist =
          Enum.zip_with(:binary.bin_to_list(binary1), :binary.bin_to_list(binary2), fn a, b ->
            for(<<bit::1 <- :binary.encode_unsigned(Bitwise.bxor(a, b))>>,
              do: bit
            )
            |> Enum.sum()
          end)
          |> Enum.sum()

        Logger.debug("Hamming distance between #{hash1} and #{hash2} : #{dist}")
        {:ok, dist}
      else
        Logger.debug("Unequal length!")
        {:error, :unequal_length}
      end
    else
      _ -> {:error, :invalid_base64}
    end
  end

  # Returns `{media_version_id, hashes}` for all source material that the given media could be a
  # duplicate of. Projects can have tens of thousands of pieces of source material, so we must not
  # load more than that.
  defp get_candidates(%Media{} = media) do
    from(v in MediaVersion,
      join: m in Media,
      on: v.media_id == m.id,
      where: m.project_id == ^media.project_id and m.id != ^media.id and not m.deleted,
      where: is_nil(m.attr_restrictions) or m.attr_restrictions == ^[],
      where: v.visibility == :visible,
      where:
        fragment("jsonb_path_exists(?, '$[*].perceptual_hashes.computed[*].hash')", v.artifacts),
      order_by: [desc: m.inserted_at, desc: m.id, asc: v.scoped_id],
      select:
        {v.id,
         fragment(
           "jsonb_path_query_array(?, '$[*].perceptual_hashes.computed[*].hash')",
           v.artifacts
         )}
    )
    |> Repo.all()
  end

  defp similar?(hashes, other_hashes) do
    Enum.any?(other_hashes, fn other_hash ->
      Enum.any?(hashes, fn hash ->
        case hamming_distance(other_hash, hash) do
          {:ok, dist} -> dist <= @hamming_threshold
          _ -> false
        end
      end)
    end)
  end

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"media_version_id" => id} = _args}) do
    version = Material.get_media_version!(id)
    media = Material.get_media_for_edit!(version.media_id)

    if is_nil(media.project_id) do
      raise "Media #{media.id} has no project id"
    end

    Logger.info("Checking for duplicate artifacts: #{media.slug} (version id=#{version.id})")

    # We look for source material whose perceptual hashes are similar to those of this version
    hashes = get_hashes(version)
    candidates = if Enum.empty?(hashes), do: [], else: get_candidates(media)

    duplicate_ids = for {id, other_hashes} <- candidates, similar?(hashes, other_hashes), do: id

    Logger.info("Found #{length(duplicate_ids)} potential duplicates for #{media.slug}")

    if Enum.empty?(duplicate_ids) do
      Logger.info("No duplicates found for #{media.slug}")
    else
      Logger.info("Found duplicates for #{media.slug}: #{inspect(duplicate_ids)}")

      # We then post a comment on the media version with the results.
      Platform.Updates.post_bot_comment(
        media,
        "Source material in [[#{Material.get_human_readable_media_version_name(media, version)}]] may have already been added to incidents in this project. Please check the following source material for possible duplicates: #{get_names(duplicate_ids) |> Enum.map_join(", ", &"[[#{&1}]]")}"
      )
    end

    :ok
  end

  # The human-readable names of the media versions, in the given order
  defp get_names(media_version_ids) do
    names =
      from(v in MediaVersion,
        where: v.id in ^media_version_ids,
        join: m in assoc(v, :media),
        join: p in assoc(m, :project),
        select:
          {v.id, struct(v, [:id, :scoped_id]), struct(m, [:id, :slug, :project_id]),
           struct(p, [:id, :code])}
      )
      |> Repo.all()
      |> Map.new(fn {id, version, media, project} ->
        {id, Material.get_human_readable_media_version_name(%{media | project: project}, version)}
      end)

    Enum.map(media_version_ids, &Map.fetch!(names, &1))
  end
end
