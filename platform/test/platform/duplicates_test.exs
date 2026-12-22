defmodule Platform.DuplicatesTest do
  use Platform.DataCase, async: true

  alias Platform.Workers.DuplicateDetector

  describe "hamming_distance" do
    test "hamming_distance/2 returns the hamming distance between two perceptual hashes" do
      assert DuplicateDetector.hamming_distance("5hJZnFmbWY4=", "5xNYjEmb2Y4=") == {:ok, 6}
      assert DuplicateDetector.hamming_distance("5hJZnFmbWY4=", "5hJZnFmbWY4=") == {:ok, 0}

      assert DuplicateDetector.hamming_distance("1203fhadsou", "whaoiadfasdf") ==
               {:error, :invalid_base64}

      assert DuplicateDetector.hamming_distance("aG8=", "YWRpb2FmZGZzaW8=") ==
               {:error, :unequal_length}
    end
  end

  describe "perform" do
    import Ecto.Query
    import Platform.MaterialFixtures
    import Platform.ProjectsFixtures
    alias Platform.{Material, Repo, Updates}

    defp add_version(media, hash, attrs \\ %{}) do
      version = media_version_fixture()

      artifact = %Material.MediaVersion.MediaVersionArtifact{
        id: Ecto.UUID.generate(),
        type: :media,
        perceptual_hashes: if(hash, do: %{"computed" => [%{"type" => "x", "hash" => hash}]})
      }

      Material.MediaVersion
      |> where(id: ^version.id)
      |> Repo.update_all(
        set: [
          media_id: media.id,
          scoped_id: System.unique_integer([:positive]),
          visibility: Map.get(attrs, :visibility, :visible),
          artifacts: [artifact]
        ]
      )

      Material.get_media_version!(version.id)
    end

    defp comments(media) do
      Updates.get_updates_for_media(media) |> Enum.map(& &1.explanation) |> Enum.reject(&is_nil/1)
    end

    test "comments with the similar source material in the project, if any" do
      project = project_fixture()

      [media, similar, different, hidden, restricted, deleted, unhashed] =
        for _ <- 1..7, do: media_fixture(%{project_id: project.id})

      elsewhere = media_fixture(%{project_id: project_fixture().id})

      version = add_version(media, "5hJZnFmbWY4=")
      match = add_version(similar, "5xNYjEmb2Y4=")
      add_version(similar, "AAAAAAAAAAA=")
      add_version(different, "AAAAAAAAAAA=")
      add_version(hidden, "5hJZnFmbWY4=", %{visibility: :hidden})
      add_version(unhashed, nil)
      for m <- [restricted, deleted, elsewhere], do: add_version(m, "5hJZnFmbWY4=")

      Repo.update_all(where(Material.Media, id: ^restricted.id),
        set: [attr_restrictions: ["Hidden"]]
      )

      Repo.update_all(where(Material.Media, id: ^deleted.id), set: [deleted: true])

      run = fn v -> DuplicateDetector.perform(%Oban.Job{args: %{"media_version_id" => v.id}}) end
      assert run.(version) == :ok

      assert [comment] = comments(media)

      name = fn m, v ->
        "[[#{Material.get_human_readable_media_version_name(Material.get_media!(m.id), v)}]]"
      end

      assert comment ==
               "Source material in #{name.(media, version)} may have already been added to incidents in this project. Please check the following source material for possible duplicates: #{name.(similar, match)}"

      # No hashes, nothing to compare
      assert run.(add_version(unhashed, nil)) == :ok
      assert comments(unhashed) == []
    end
  end
end
