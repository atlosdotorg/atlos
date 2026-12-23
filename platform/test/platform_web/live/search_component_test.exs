defmodule PlatformWeb.SearchComponentTest do
  use PlatformWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Platform.ProjectsFixtures

  setup :register_and_log_in_user

  test "searches when opened, not on page load", %{conn: conn, user: user} do
    project_fixture(%{name: "Findable project"}, owner: user)

    {:ok, view, _html} = live(conn, "/notifications")

    search = element(view, "#globalsearch")
    assert render(search) =~ "Loading..."
    refute render(search) =~ "Findable project"

    # The GlobalSearch hook pushes this when the user opens the search.
    view |> with_target("#globalsearch") |> render_hook("search", %{"query" => ""})

    assert render(search) =~ "Findable project"
    refute render(search) =~ "Loading..."
  end
end
