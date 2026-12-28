defmodule PlatformWeb.AdminlandUsageTest do
  use PlatformWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Platform.AccountsFixtures
  import Platform.MaterialFixtures
  import Platform.ProjectsFixtures

  alias Platform.Accounts
  alias Platform.Updates

  setup %{conn: conn} do
    admin = admin_user_fixture()
    project = project_fixture(%{name: "Rail Damage"}, owner: admin)
    media = media_fixture(%{project_id: project.id})
    comment!(media, admin)

    %{conn: log_in_user(conn, admin), admin: admin, project: project, media: media}
  end

  defp comment!(media, user) do
    {:ok, update} =
      Updates.change_from_comment(media, user, %{"explanation" => "A comment."})
      |> Updates.create_update_from_changeset()

    update
  end

  defp chart(view, id \\ "#usage-explorer") do
    [json] = view |> render() |> Floki.parse_document!() |> Floki.attribute(id, "data-chart")
    Jason.decode!(json)
  end

  defp total(view),
    do: view |> element("#usage-total") |> render() |> Floki.text() |> String.trim()

  test "only admins can see usage", %{project: project} do
    conn = build_conn() |> log_in_user(user_fixture())

    for path <- ["", "/project/#{project.id}", "/user/someone"] do
      assert {:error, {:redirect, %{to: "/"}}} = live(conn, "/adminland/usage" <> path)
    end
  end

  test "shows contributions by activity to begin with", %{conn: conn} do
    {:ok, view, html} = live(conn, "/adminland/usage")

    assert html =~ "Comments"
    assert total(view) == "1"
    assert %{"series" => [%{"key" => "comments", "values" => values}]} = chart(view)
    assert List.last(values) == 1
    refute has_element?(view, "a", "Undo")

    for {metric, number} <- [contributions: "1", uploads: "0", incidents: "0", active: "1"] do
      assert has_element?(view, "#usage-tile-#{metric} span", number)
    end
  end

  test "waits to count until connected", %{conn: conn, admin: admin, project: project} do
    for path <- ["", "/project/#{project.id}", "/user/#{admin.username}"] do
      conn = get(conn, "/adminland/usage" <> path)
      assert html_response(conn, 200) =~ "Loading usage"
      {:ok, _view, html} = live(conn)
      refute html =~ "Loading usage"
    end
  end

  test "people and projects that don't exist aren't found", %{conn: conn} do
    for path <- ["/project/#{Ecto.UUID.generate()}", "/user/nobody"] do
      assert_error_sent(404, fn -> get(conn, "/adminland/usage" <> path) end)
    end
  end

  test "drills down by clicking rows, and undoes it", context do
    %{conn: conn, admin: admin, project: project} = context
    {:ok, view, _} = live(conn, "/adminland/usage")

    view |> element("#usage-row-comments a") |> render_click()
    assert_patch(view, "/adminland/usage?metric=comments&split=project")

    view |> element("#usage-row-#{project.id} a") |> render_click()

    assert_patch(
      view,
      "/adminland/usage?metric=comments&split=person&f_project=#{project.id}"
    )

    assert has_element?(view, "[aria-label='Remove filter: Rail Damage']")
    assert has_element?(view, "a", "About Rail Damage")
    assert has_element?(view, "#usage-row-#{admin.id} a", admin.username)

    view |> element("a", "Undo") |> render_click()
    assert_patch(view, "/adminland/usage?metric=comments&split=project")
    view |> element("a", "Undo") |> render_click()
    assert_patch(view, "/adminland/usage")
    refute has_element?(view, "a", "Undo")
  end

  test "sorting isn't a step to undo", %{conn: conn} do
    {:ok, view, _} = live(conn, "/adminland/usage")
    view |> element("th a", "Change") |> render_click()
    assert_patch(view, "/adminland/usage?sort=change&order=asc")
    refute has_element?(view, "a", "Undo")
  end

  test "changes the metric and split with the menus", %{conn: conn} do
    {:ok, view, _} = live(conn, "/adminland/usage")

    view |> form("#usage-question", metric: "active") |> render_change()
    assert_patch(view, "/adminland/usage?metric=active")
    assert total(view) == "1"
    # People aren't stacked; the parts are there to point at
    assert %{"series" => [%{"key" => "total"}], "parts" => %{"comments" => _}} = chart(view)

    view |> form("#usage-question", split: "month") |> render_change()
    assert_patch(view, "/adminland/usage?metric=active&split=month")

    # There is no split to submit here, since its menu is disabled
    view |> form("#usage-question", metric: "signups") |> render_change()
    assert_patch(view, "/adminland/usage?metric=signups&split=total")
    view |> form("#usage-question", metric: "edits") |> render_change()
    assert_patch(view, "/adminland/usage?metric=edits&split=total")
    assert total(view) == "0"
  end

  test "searches for filters and applies them", %{conn: conn, media: media, project: project} do
    other_project = project_fixture(%{name: "Vessel Tracking"})
    {:ok, view, _} = live(conn, "/adminland/usage")

    view |> element("button", "Filter") |> render_click()
    assert has_element?(view, "#usage-filters button", "Rail Damage")

    view |> form("#usage-filters form", search: "vessel") |> render_change()
    refute has_element?(view, "#usage-filters button", "Rail Damage")

    # Wildcards are searched for literally
    view |> form("#usage-filters form", search: "%") |> render_change()
    assert has_element?(view, "#usage-filters", "No matches.")

    view |> form("#usage-filters form", search: "vessel") |> render_change()
    view |> element("#usage-filters button", "Vessel Tracking") |> render_click()
    assert_patch(view, "/adminland/usage?f_project=#{other_project.id}")
    assert total(view) == "0"
    assert has_element?(view, "#usage-filters button[aria-checked=true]", "Vessel Tracking")

    view |> form("#usage-filters form", search: "rail") |> render_change()
    view |> element("#usage-filters button", "Rail Damage") |> render_click()
    assert total(view) == "1"
    assert has_element?(view, "[aria-label='Remove filter: Vessel Tracking or Rail Damage']")

    view |> element("[aria-label^='Remove filter']") |> render_click()
    assert_patch(view, "/adminland/usage")

    assert media.project_id == project.id
  end

  test "every ready-made view works", %{conn: conn} do
    {:ok, view, _} = live(conn, "/adminland/usage")
    view |> element("button", "Views") |> render_click()

    paths =
      view
      |> element("#usage-views")
      |> render()
      |> Floki.parse_fragment!()
      |> Floki.attribute("a", "href")

    assert length(paths) == 5

    for path <- paths do
      {:ok, view, _} = live(conn, path)
      assert total(view) == if(path =~ "uploads", do: "0", else: "1")
    end
  end

  test "goes to custom dates once they are complete", %{conn: conn} do
    {:ok, view, _} = live(conn, "/adminland/usage")
    view |> element("a", "Custom") |> render_click()

    view |> form("#usage-dates", from: "", to: "2026-01-31") |> render_change()
    view |> form("#usage-dates", from: "2026-01-01", to: "2026-01-31") |> render_change()
    assert_patch(view, "/adminland/usage?range=custom&from=2026-01-01&to=2026-01-31")
    assert has_element?(view, "section", "Jan 1 – Jan 31, 2026")
    assert total(view) == "0"
  end

  test "survives a nonsensical URL", %{conn: conn} do
    {:ok, view, _} =
      live(
        conn,
        "/adminland/usage?metric=x&split=x&range=x&f_project=x&f_person=nobody&sort=x&f_month=x"
      )

    assert total(view) == "0"
  end

  test "the project page", %{conn: conn, admin: admin, project: project} do
    {:ok, view, html} = live(conn, "/adminland/usage/project/#{project.id}?range=4w")

    assert html =~ "Rail Damage"
    assert html =~ admin.username
    assert length(chart(view, "#usage-project-chart")["total"]) == 28
    assert has_element?(view, "a[href='/adminland/usage?range=4w&f_project=#{project.id}']")

    view |> element("a", "Custom") |> render_click()
    view |> form("#usage-dates", from: "2026-01-01", to: "2026-01-31") |> render_change()

    assert_patch(
      view,
      "/adminland/usage/project/#{project.id}?range=custom&from=2026-01-01&to=2026-01-31"
    )
  end

  test "the person page", %{conn: conn, media: media, project: project} do
    person = user_fixture()

    {:ok, _} =
      Platform.Projects.create_project_membership(%{
        project_id: project.id,
        username: person.username,
        role: :editor
      })

    comment!(media, person)

    {:ok, view, html} = live(conn, "/adminland/usage/user/#{person.username}")
    assert html =~ "Not yet recorded"
    assert html =~ "Rail Damage"
    assert Enum.sum(chart(view, "#usage-person-chart")["total"]) == 1

    # Once they visit, we know when they were last seen
    build_conn() |> log_in_user(person) |> get("/home")
    assert %{last_seen_at: %NaiveDateTime{}} = Accounts.get_user!(person.id)
    {:ok, _, html} = live(conn, "/adminland/usage/user/#{person.username}")
    refute html =~ "Not yet recorded"
  end
end
