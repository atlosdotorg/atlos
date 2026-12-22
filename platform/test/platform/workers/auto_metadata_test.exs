defmodule Platform.Workers.AutoMetadataTest do
  use Platform.DataCase, async: true

  import Platform.MaterialFixtures

  alias Platform.Material
  alias Platform.Workers.AutoMetadata

  defp perform(media, id \\ nil) do
    AutoMetadata.perform(%Oban.Job{id: id, args: %{"media_id" => media.id}})
  end

  defp auto_metadata(media), do: Repo.get!(Material.Media, media.id).auto_metadata

  defp insert_job!(args, state) do
    AutoMetadata.new(args) |> Ecto.Changeset.put_change(:state, state) |> Repo.insert!()
  end

  test "only rewrites the metadata if it has changed" do
    media = media_fixture()
    assert :ok = perform(media)

    metadata = auto_metadata(media)
    assert metadata["source_urls"] == []
    assert metadata["project_code"] == media.project.code
    assert metadata["displayed_slug"] == Material.Media.slug_to_display(media)
    assert {:ok, _, _} = DateTime.from_iso8601(metadata["time_generated"])

    # Nothing changed, so not even the time is updated
    assert :ok = perform(media)
    assert auto_metadata(media) == metadata

    {:ok, version} =
      Material.create_media_version(media, %{
        upload_type: :direct,
        status: :pending,
        source_url: "https://example.com/a"
      })

    assert :ok = perform(media)
    updated = auto_metadata(media)
    assert updated["source_urls"] == ["https://example.com/a"]
    assert [%{"page_title" => "https://example.com/a"}] = updated["artifacts"]
    assert updated["time_generated"] != metadata["time_generated"]

    {:ok, _} = Material.update_media_version(version, %{visibility: :hidden})
    assert :ok = perform(media)
    assert auto_metadata(media)["source_urls"] == []
  end

  test "removes other jobs for the same media, unless they have already started" do
    media = media_fixture()
    other = media_fixture()

    current = insert_job!(%{"media_id" => media.id}, "executing")
    redundant = insert_job!(%{"media_id" => media.id}, "available")
    started = insert_job!(%{"media_id" => media.id}, "executing")
    unrelated = insert_job!(%{"media_id" => other.id}, "available")

    assert :ok = perform(media, current.id)

    refute Repo.get(Oban.Job, redundant.id)
    for job <- [current, started, unrelated], do: assert(Repo.get(Oban.Job, job.id))
  end
end
