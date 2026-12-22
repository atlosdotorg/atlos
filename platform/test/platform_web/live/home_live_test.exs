defmodule PlatformWeb.HomeLiveTest do
  use PlatformWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Platform.MaterialFixtures

  alias Platform.{Material, Notifications, Projects, Repo, Updates}
  alias Platform.Updates.Update

  setup :register_and_log_in_user

  defp comment(media, user, text, attrs \\ %{}) do
    seconds = System.unique_integer([:positive, :monotonic])

    Repo.insert!(
      struct!(
        %Update{
          type: :comment,
          explanation: text,
          media_id: media.id,
          user_id: user.id,
          # Later calls are more recent
          inserted_at:
            ~N[2024-01-01 00:00:00]
            |> NaiveDateTime.add(seconds)
            |> NaiveDateTime.truncate(:second)
        },
        attrs
      )
    )
  end

  test "recent updates show each incident's three newest updates", %{conn: conn, user: user} do
    media = media_fixture(%{}, for_user: user)
    for i <- 1..5, do: comment(media, user, "comment number #{i}")

    # Several unread notifications shouldn't make an incident appear several times
    for _ <- 1..3 do
      {:ok, _} =
        Notifications.create_notification(%{
          type: :message,
          content: "hi",
          user_id: user.id,
          media_id: media.id
        })
    end

    {:ok, view, _} = live(conn, "/home")
    feed = view |> element("#feed-load-more") |> has_element?()
    html = view |> render() |> without_search()

    assert feed
    refute html =~ "comment number 2"
    for i <- 3..5, do: assert(html |> String.split("comment number #{i}") |> length() == 2)

    assert :binary.match(html, "comment number 3") < :binary.match(html, "comment number 5")
    assert view |> element("#feed-load-more") |> render_click() =~ "comment number 5"
  end

  test "doesn't show incidents from other projects", %{conn: conn, user: user} do
    other = media_fixture(%{attr_description: "someone else's incident"})
    comment(other, user, "someone else's comment")

    {:ok, _view, html} = live(conn, "/home")
    refute html =~ "someone else"
  end

  test "hidden updates are only visible to managers", %{user: user} do
    media = media_fixture(%{}, for_user: user)
    for i <- 1..3, do: comment(media, user, "visible #{i}")
    for i <- 1..3, do: comment(media, user, "hidden #{i}", %{hidden: true})

    explanations = fn ->
      Updates.get_latest_viewable_updates([media], user, 3)
      |> Map.get(media.id, [])
      |> Enum.map(& &1.explanation)
    end

    assert explanations.() == ["visible 3", "visible 2", "visible 1"]

    set_role(media, user, :manager)
    assert explanations.() == ["hidden 3", "hidden 2", "hidden 1"]

    set_role(media, user, :data_only_viewer)
    assert explanations.() == []
  end

  test "updates can be restricted to a user's own, however many newer ones there are", %{
    user: user
  } do
    media = media_fixture(%{}, for_user: user)
    author = Platform.AccountsFixtures.user_fixture()
    for i <- 1..2, do: comment(media, author, "theirs #{i}")
    for i <- 1..5, do: comment(media, user, "mine #{i}")

    updates = Updates.get_latest_viewable_updates([media], user, 3, restrict_to_user: author)
    assert Enum.map(updates[media.id], & &1.explanation) == ["theirs 2", "theirs 1"]
  end

  test "recently updated media are ordered by their latest update", %{user: user} do
    [a, b, c] = for _ <- 1..3, do: media_fixture(%{}, for_user: user)
    for m <- [b, a, c, a], do: comment(m, user, "hi")

    ids = fn opts ->
      Material.get_recently_updated_media_paginated([for_user: user] ++ opts)
      |> Enum.map(& &1.id)
    end

    assert ids.([]) == [a.id, c.id, b.id]
    assert ids.(limit: 1, offset: 1) == [c.id]
    assert ids.(restrict_to_project_id: b.project_id) == [b.id]

    {:ok, _} = Material.subscribe_user(b, user)
    assert ids.(limit_to_subscriptions: true) == [b.id]
    assert ids.(limit_to_assignments: true) == []

    [media | _] = Material.get_recently_updated_media_paginated(for_user: user)
    assert length(media.updates) == 2
    assert media.last_update_time
  end

  test "an idle page doesn't keep its contents in memory", %{conn: conn, user: user} do
    text = String.duplicate("a very long description ", 20)
    media = for _ <- 1..10, do: media_fixture(%{attr_description: text}, for_user: user)
    for m <- media, i <- 1..3, do: comment(m, user, "comment #{i}")

    {:ok, view, html} = live(conn, "/home")
    assert html =~ "a very long description"

    send(view.pid, {PlatformWeb.ReleaseMemory, :release})
    state = :sys.get_state(view.pid)

    refute inspect(state, limit: :infinity, printable_limit: :infinity) =~
             "a very long description"

    {:dictionary, dictionary} = Process.info(view.pid, :dictionary)

    refute Enum.any?(dictionary, fn {key, _} ->
             is_tuple(key) and elem(key, 0) in [Projects, Material.Attribute]
           end)

    # The page remains intact and usable
    assert render(view) =~ "a very long description"
    assert view |> element("#feed-load-more") |> render_click() =~ "comment 3"
  end

  test "load more appends older incidents, without duplicates", %{conn: conn, user: user} do
    media = for _ <- 1..15, do: media_fixture(%{}, for_user: user)
    for m <- Enum.reverse(media), do: comment(m, user, "comment on #{m.slug}")

    {:ok, view, html} = live(conn, "/home")
    slugs = Enum.map(media, & &1.slug)

    shown = fn html ->
      Regex.scan(~r/comment on (\w+)/, without_search(html)) |> Enum.map(&List.last/1)
    end

    assert shown.(html) == Enum.take(slugs, 10)
    assert view |> element("#feed-load-more") |> render_click() |> shown.() == slugs
  end

  test "finds incidents whose latest update is much older than others'", %{user: user} do
    [quiet1, quiet2, busy] = for _ <- 1..3, do: media_fixture(%{}, for_user: user)
    Repo.delete_all(Update)

    time = &NaiveDateTime.add(~N[2024-01-01 00:00:00], &1)
    comment(quiet1, user, "oldest", %{inserted_at: time.(0)})
    comment(quiet2, user, "older", %{inserted_at: time.(1)})
    {:ok, _} = Material.subscribe_user(quiet1, user)

    now = time.(0)

    Repo.insert_all(
      Update,
      for i <- 1..1100 do
        %{
          id: Ecto.UUID.generate(),
          type: :comment,
          media_id: busy.id,
          user_id: user.id,
          # Several updates in each second, so that there are ties
          inserted_at: time.(100 + div(i, 10)),
          updated_at: now
        }
      end
    )

    list = fn opts ->
      [for_user: user] |> Keyword.merge(opts) |> Material.list_recently_updated_media_ids()
    end

    ids = [busy.id, quiet2.id, quiet1.id]

    assert Enum.map(list.([]), &elem(&1, 0)) == ids
    assert {busy.id, time.(210)} == hd(list.(limit: 1))
    assert Enum.map(list.(limit: 2), &elem(&1, 0)) == Enum.take(ids, 2)
    assert Enum.map(list.(limit: 2, offset: 1), &elem(&1, 0)) == Enum.drop(ids, 1)
    assert Enum.map(list.(restrict_to_user: user), &elem(&1, 0)) == ids
    assert [{quiet1.id, time.(0)}] == list.(limit_to_subscriptions: true)
    assert [] == list.(limit_to_assignments: true)
    assert [{quiet2.id, time.(1)}] == list.(restrict_to_project_id: quiet2.project_id)
  end

  test "only searches once the search palette is opened", %{conn: conn, user: user} do
    media = media_fixture(%{attr_description: "a searchable description"}, for_user: user)
    {:ok, view, _} = live(conn, "/projects")

    refute view |> element("#globalsearch") |> render() =~ media.slug

    assert view |> element("#globalsearch") |> render_hook("open", %{}) =~ media.slug

    search = fn query ->
      view |> element("#globalsearch-form") |> render_change(%{"query" => query})
      view |> element("#globalsearch") |> render()
    end

    assert search.("nonexistent") =~ "No results found"
    assert search.("searchable") =~ media.slug

    # Opening it again keeps the query
    search.("nonexistent")
    assert view |> element("#globalsearch") |> render_hook("open", %{}) =~ "No results found"
  end

  # The search palette is on every page, and also lists recent updates
  defp without_search(html) do
    html |> Floki.parse_document!() |> Floki.filter_out("#globalsearch") |> Floki.raw_html()
  end

  defp set_role(media, user, role) do
    Projects.get_project_membership_by_user_and_project(user, media.project)
    |> Ecto.Changeset.change(role: role)
    |> Repo.update!()

    # Memberships are cached for a few seconds
    Memoize.invalidate(Projects)
  end
end
