defmodule PlatformWeb.QueryCountTest do
  @moduledoc """
  Pages shouldn't run more queries as projects grow: a query per incident, attribute, update, or member
  goes unnoticed in small projects, and takes seconds in large ones.
  """
  use PlatformWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Platform.ProjectsFixtures

  alias Platform.{Accounts, Material, Notifications, Projects, Repo}
  alias Platform.Updates.Update

  setup :register_and_log_in_user

  # The size of everything that a page might loop over
  defp project(user, size) do
    attributes =
      for i <- 1..size, type <- [:text, :select, :multi_select] do
        %{
          name: "#{type} #{i}",
          type: type,
          options: if(type == :text, do: [], else: ["one", "two"]),
          enabled: true
        }
      end

    {:ok, project} =
      Projects.update_project(project_fixture(%{}, owner: user), %{attributes: attributes})

    others =
      for _ <- 1..size do
        other = Platform.AccountsFixtures.user_fixture()

        {:ok, _} =
          Projects.create_project_membership(%{
            project_id: project.id,
            username: other.username,
            role: :editor
          })

        other
      end

    media =
      for i <- 1..size do
        {:ok, media} =
          Material.create_media(%{
            attr_description: "Incident number #{i}",
            attr_sensitive: ["Not Sensitive"],
            attr_status: "To Do",
            attr_tags: ["tag #{i}"],
            project_id: project.id
          })

        for other <- others do
          Repo.insert!(%Update{
            type: :comment,
            explanation: "hello",
            search_metadata: "",
            media_id: media.id,
            user_id: other.id
          })

          {:ok, _} = Material.subscribe_user(media, other)
        end

        for j <- 1..size do
          {:ok, _} =
            Material.create_media_version(media, %{
              source_url: "https://example.com/#{j}",
              upload_type: :direct,
              status: :complete
            })
        end

        {:ok, _} = Material.subscribe_user(media, user)

        {:ok, _} =
          Notifications.create_notification(%{
            type: :message,
            content: "hi",
            user_id: user.id,
            media_id: media.id
          })

        media
      end

    %{project: project, media: hd(media)}
  end

  defp count_queries(fun) do
    counter = :counters.new(1, [])
    id = make_ref()

    :telemetry.attach(
      id,
      [:platform, :repo, :query],
      fn _, _, _, _ -> :counters.add(counter, 1, 1) end,
      nil
    )

    fun.()
    :telemetry.detach(id)
    :counters.get(counter, 1)
  end

  # The number of projects that were loaded with all of their attributes, which can be megabytes each
  defp count_projects_loaded_with_attributes(fun) do
    counter = :counters.new(1, [])
    id = make_ref()

    :telemetry.attach(
      id,
      [:platform, :repo, :query],
      fn _, _, %{query: query, result: result}, _ ->
        with true <- query =~ ~r/SELECT .*"attributes".* FROM "projects"/,
             {:ok, %{num_rows: n}} <- result do
          :counters.add(counter, 1, n)
        end
      end,
      nil
    )

    fun.()
    :telemetry.detach(id)
    :counters.get(counter, 1)
  end

  # Loads the page twice: as a page, and as a live view. Queries that run in parallel sometimes both look
  # up something that's cached afterwards, so the exact number varies slightly.
  defp load(conn, path) do
    for _ <- 1..3 do
      Memoize.invalidate()

      count_queries(fn ->
        {:ok, view, _html} = live(conn, path)
        render(view)
      end)
    end
    |> Enum.min()
  end

  test "the number of queries doesn't depend on the size of the project", %{
    conn: conn,
    user: user
  } do
    user = Accounts.get_user!(user.id)
    text = fn project -> Enum.find(project.attributes, &(&1.type == :text)).id end

    pages = [
      {"/home", fn _ -> "/home" end},
      {"/projects", fn _ -> "/projects" end},
      {"/notifications", fn _ -> "/notifications" end},
      {"/profile", fn _ -> "/profile/#{user.username}" end},
      {"cards", &"/incidents?project_id=#{&1.project.id}&display=cards"},
      {"table", &"/incidents?project_id=#{&1.project.id}&display=table"},
      {"map", &"/incidents?project_id=#{&1.project.id}&display=map"},
      {"search", &"/incidents?project_id=#{&1.project.id}&display=cards&query=number"},
      {"project overview", &"/projects/#{&1.project.id}"},
      {"project map", &"/projects/#{&1.project.id}/map"},
      {"project access", &"/projects/#{&1.project.id}/access"},
      {"project settings", &"/projects/#{&1.project.id}/edit"},
      {"project queue", &"/projects/#{&1.project.id}/queue"},
      {"incident", &"/incidents/#{&1.media.slug}"},
      {"incident card", &"/incidents/#{&1.media.slug}/card"},
      {"edit", &"/incidents/#{&1.media.slug}/update/#{text.(&1.project)}"},
      {"history", &"/incidents/#{&1.media.slug}/history/#{text.(&1.project)}"}
    ]

    counts = fn size ->
      sample = project(user, size)
      for {name, path} <- pages, into: %{}, do: {name, load(conn, path.(sample))}
    end

    small = counts.(2)
    # On its own, so that pages that cover all projects don't include the small one
    Repo.delete_all(Platform.Projects.ProjectMembership)
    large = counts.(8)

    # The large project has six more of everything, so a query for each would add at least that many. A
    # smaller difference is due to timing (see `load/2`).
    grew =
      for {name, count} <- large,
          count > small[name] + 3,
          do: "#{name}: #{small[name]} -> #{count}"

    assert grew == []
  end

  test "pages don't load the attributes of a user's other projects", %{conn: conn, user: user} do
    %{project: project, media: media} = project(user, 2)

    pages = [
      "/home",
      "/projects",
      "/incidents",
      "/incidents?project_id=#{project.id}&display=cards",
      "/incidents?project_id=#{project.id}&display=table",
      "/incidents?project_id=#{project.id}&display=map",
      "/projects/#{project.id}",
      "/projects/#{project.id}/edit",
      "/projects/#{project.id}/access",
      "/projects/#{project.id}/queue",
      "/incidents/#{media.slug}",
      "/incidents/#{media.slug}/update/description",
      "/incidents/#{media.slug}/history/description",
      "/incidents/#{media.slug}/upload",
      "/incidents/#{media.slug}/upload/copy"
    ]

    count = fn ->
      Map.new(pages, fn path ->
        Memoize.invalidate()
        {path, count_projects_loaded_with_attributes(fn -> {:ok, _, _} = live(conn, path) end)}
      end)
    end

    before = count.()
    assert before["/incidents/#{media.slug}"] > 0

    for _ <- 1..3, do: project_fixture(%{}, owner: user)
    assert count.() == before
  end
end
