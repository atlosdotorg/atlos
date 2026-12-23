defmodule Platform.GlobalSearchTest do
  use Platform.DataCase, async: true

  import Ecto.Query
  import Platform.AccountsFixtures
  import Platform.MaterialFixtures
  import Platform.ProjectsFixtures

  alias Platform.GlobalSearch
  alias Platform.Material
  alias Platform.Material.{Media, MediaVersion}
  alias Platform.Repo

  # config/test.exs sets the recent window to 4 rows.

  # Creates an incident and a piece of source material, both `age` hours old.
  defp material(project, age, url \\ nil) do
    media = media_fixture(%{project_id: project.id})

    {:ok, version} =
      Material.create_media_version(media, %{
        file_location: "location",
        file_size: 42,
        source_url: url || "https://example.com/#{age}",
        type: :image,
        duration_seconds: 30,
        mime_type: "image/png",
        client_name: "upload.png"
      })

    at =
      NaiveDateTime.utc_now() |> NaiveDateTime.add(-age * 3600) |> NaiveDateTime.truncate(:second)

    Repo.update_all(from(m in Media, where: m.id == ^media.id), set: [inserted_at: at])
    Repo.update_all(from(v in MediaVersion, where: v.id == ^version.id), set: [inserted_at: at])
    {media.id, version.id}
  end

  defp ids(results), do: Enum.map(results, & &1.item.id)

  defp assert_recents(results, expected) do
    assert ids(results.media) == Enum.map(expected, &elem(&1, 0))
    assert ids(results.media_versions) == Enum.map(expected, &elem(&1, 1))
  end

  setup do
    user = user_fixture()
    mine = project_fixture(%{}, owner: user)
    other = project_fixture(%{name: "other"}, owner: user_fixture())
    %{user: user, mine: mine, other: other}
  end

  test "blank search returns the newest visible items", %{user: user, mine: mine, other: other} do
    [_oldest, c, b, a] = for age <- [40, 30, 20, 10], do: material(mine, age)
    material(other, 15)

    assert_recents(GlobalSearch.perform_search("", user), [a, b, c])
  end

  test "blank search finds visible items older than the recent window", %{
    user: user,
    mine: mine,
    other: other
  } do
    [_oldest, c, b, a] = for age <- [400, 300, 200, 100], do: material(mine, age)
    for age <- 1..6, do: material(other, age)

    assert_recents(GlobalSearch.perform_search("", user), [a, b, c])
  end

  test "blank search returns nothing for a user without projects", %{other: other} do
    for age <- 1..6, do: material(other, age)

    results = GlobalSearch.perform_search("", user_fixture())

    assert Enum.all?(results, fn {_type, items} -> items == [] end)
  end

  test "whitespace-only and punctuation-only searches behave like a blank one", %{
    user: user,
    mine: mine
  } do
    expected = for age <- [1, 2, 3], do: material(mine, age)
    for age <- 4..6, do: material(mine, age)

    for query <- [" ", "   ", "!", " ? "] do
      assert_recents(GlobalSearch.perform_search(query, user), expected)
    end
  end

  test "a search with terms still ranks matches first", %{user: user, mine: mine} do
    {_, match} = material(mine, 500, "https://example.com/needle")
    for age <- 1..5, do: material(mine, age)

    assert ids(GlobalSearch.perform_search("needle", user).media_versions) == [match]
    assert ids(GlobalSearch.perform_search(" needle ", user).media_versions) == [match]
  end
end
