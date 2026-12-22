defmodule Platform.GlobalSearchTest do
  use Platform.DataCase, async: true

  import Ecto.Query
  import Platform.AccountsFixtures
  import Platform.MaterialFixtures
  import Platform.ProjectsFixtures

  alias Platform.GlobalSearch
  alias Platform.Material
  alias Platform.Repo
  alias Platform.Updates

  setup do
    user = user_fixture()
    project = project_fixture(%{}, owner: user)

    # Oldest first, one hour apart
    items =
      for i <- 1..5 do
        media = media_fixture(%{project_id: project.id, attr_description: "incident no#{i}"})

        {:ok, version} =
          Material.create_media_version(media, %{
            upload_type: :direct,
            status: :complete,
            source_url: "https://example.com/no#{i}"
          })

        {:ok, update} =
          Updates.change_from_comment(media, user, %{"explanation" => "comment no#{i}"})
          |> Updates.create_update_from_changeset()

        at = NaiveDateTime.add(~N[2024-01-01 00:00:00], i * 3600)

        for %schema{id: id} <- [media, version, update] do
          Repo.update_all(from(x in schema, where: x.id == ^id), set: [inserted_at: at])
        end

        %{media: media.id, media_versions: version.id, updates: update.id}
      end

    # Must never be visible to the user
    other = media_fixture()

    {:ok, _} =
      Material.create_media_version(other, %{
        upload_type: :direct,
        status: :complete,
        source_url: "https://example.com/other"
      })

    {:ok, user: user, project: project, items: items}
  end

  defp ids(results, type), do: Enum.map(results[type], & &1.item.id)

  for query <- ["", "   ", "!", "! ?", "%", "_", "-", "\"", "…"] do
    test "#{inspect(query)} returns the user's most recent items", %{items: items} = context do
      results = GlobalSearch.perform_search(unquote(query), context.user)
      expected = items |> Enum.reverse() |> Enum.take(3)

      for type <- [:media, :media_versions, :updates] do
        assert ids(results, type) == Enum.map(expected, & &1[type])
      end

      assert ids(results, :projects) == [context.project.id]
      assert results.users == []
    end
  end

  test "blank search breaks ties deterministically", context do
    at = ~N[2024-02-01 00:00:00]

    for schema <- [Material.Media, Material.MediaVersion, Updates.Update] do
      Repo.update_all(schema, set: [inserted_at: at])
    end

    results = GlobalSearch.perform_search("", context.user)

    for type <- [:media, :media_versions, :updates] do
      expected = context.items |> Enum.map(& &1[type]) |> Enum.sort(:desc) |> Enum.take(3)
      assert ids(results, type) == expected
    end
  end

  test "blank search also returns the most recent items to users with a lot of data", context do
    at = ~N[2023-01-01 00:00:00]

    1..5001
    |> Enum.map(
      &%{slug: "old-#{&1}", project_id: context.project.id, inserted_at: at, updated_at: at}
    )
    |> Enum.chunk_every(1000)
    |> Enum.each(&Repo.insert_all(Material.Media, &1))

    results = GlobalSearch.perform_search("", context.user)

    for type <- [:media, :media_versions, :updates] do
      expected = context.items |> Enum.reverse() |> Enum.take(3) |> Enum.map(& &1[type])
      assert ids(results, type) == expected
    end
  end

  test "blank search returns nothing to users without projects" do
    results = GlobalSearch.perform_search("", user_fixture())
    assert Enum.all?(results, fn {_, items} -> items == [] end)
  end

  test "searches with terms still rank by relevance", %{items: items} = context do
    results = GlobalSearch.perform_search("no2", context.user)
    expected = Enum.at(items, 1)

    for type <- [:media, :media_versions, :updates] do
      assert ids(results, type) == [expected[type]]
    end
  end
end
