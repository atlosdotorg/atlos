defmodule PlatformWeb.MediaLive.TimelineTest do
  # Not async, since visiting the page saves the user's preferences in a separate process
  use PlatformWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Platform.MaterialFixtures
  import Platform.ProjectsFixtures

  setup :register_and_log_in_user

  setup %{user: user} do
    project = project_fixture(%{}, owner: user)

    for {description, date} <- [
          {"early incident", ~D[2022-03-01]},
          {"middle incident", ~D[2022-03-05]},
          {"late incident", ~D[2022-03-20]},
          {"undated incident", nil}
        ] do
      media_fixture(%{project_id: project.id, attr_description: description})
      |> Ecto.Changeset.change(attr_date: date)
      |> Platform.Repo.update!()
    end

    %{project: project}
  end

  defp descriptions(view) do
    Regex.scan(
      ~r/(early|middle|late|undated) incident/,
      view |> element("#timeline-feed") |> render()
    )
    |> Enum.map(&List.last/1)
  end

  defp date_inputs(view) do
    for id <- ["search-form-date-min", "search-form-date-max"] do
      view |> element("##{id}") |> render() |> Floki.parse_fragment!() |> Floki.attribute("value")
    end
  end

  test "shows every incident in chronological order", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/incidents?display=timeline")

    assert descriptions(view) == ["early", "middle", "late", "undated"]
    assert has_element?(view, "[data-timeline-undated-link]", "1 incident")
    refute has_element?(view, "#timeline-selection")
  end

  test "selecting dates on the chart fills in the date filter", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/incidents?display=timeline&query=incident&page=1")

    render_hook(view, "filter_dates", %{"min" => "2022-03-04", "max" => "2022-03-06"})

    path = assert_patch(view)

    assert URI.decode_query(URI.parse(path).query) == %{
             "attr_date_min" => "2022-03-04",
             "attr_date_max" => "2022-03-06",
             "display" => "timeline",
             "query" => "incident"
           }

    assert descriptions(view) == ["middle"]
    assert date_inputs(view) == [["2022-03-04"], ["2022-03-06"]]
    assert has_element?(view, "#timeline-selection")

    view |> element("button", "Clear dates") |> render_click()

    assert descriptions(view) == ["early", "middle", "late", "undated"]
    assert date_inputs(view) == [[], []]
    refute has_element?(view, "#timeline-selection")
  end

  test "changing the date filter updates the chart", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/incidents?display=timeline")

    view |> form("#search-form", search: %{attr_date_min: "2022-03-05"}) |> render_change()

    assert descriptions(view) == ["middle", "late"]
    assert has_element?(view, "#timeline-selected-dates", "From 5 Mar 2022")
    assert has_element?(view, "#timeline-chart[data-min='2022-03-05']")
    # What lies outside of the selection remains on the chart
    assert has_element?(view, "[data-timeline-bar][data-first='2022-03-01'][data-count='1']")

    view |> form("#search-form", search: %{attr_date_min: ""}) |> render_change()
    refute has_element?(view, "#timeline-selected-dates")
  end

  test "colors incidents by project", %{conn: conn, user: user} do
    project = project_fixture(%{color: "#4ade80"}, owner: user)

    media_fixture(%{project_id: project.id, attr_description: "located incident"})
    |> Ecto.Changeset.change(attr_geolocation: %Geo.Point{coordinates: {36.2, 49.9}, srid: 4326})
    |> Platform.Repo.update!()

    {:ok, view, _html} = live(conn, "/incidents?display=timeline&project_id=#{project.id}")

    assert has_element?(view, "[data-timeline-row] [style='background-color: #4ade80']")
    assert has_element?(view, "[data-timeline-incidents*='\"color\":\"#4ade80\"']")
  end

  test "ignores malformed dates", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/incidents?display=timeline")
    render_hook(view, "filter_dates", %{"min" => "nonsense", "max" => ""})
    assert length(descriptions(view)) == 4
  end

  test "keeps the chart when no incidents match the dates", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/incidents?display=timeline&attr_date_min=2030-01-01")
    assert descriptions(view) == []
    assert has_element?(view, "#timeline-chart")
  end
end
