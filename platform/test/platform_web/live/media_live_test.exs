defmodule PlatformWeb.MediaLiveTest do
  use PlatformWeb.ConnCase

  import Phoenix.LiveViewTest
  import Platform.MaterialFixtures

  alias Platform.Material
  alias Platform.Projects
  alias Platform.Projects.ProjectAttribute

  setup :register_and_log_in_user

  setup %{user: user} do
    {:ok, project} =
      Projects.create_project(%{code: "CSTM", name: "Custom"}, user,
        default_attributes: [
          %ProjectAttribute{name: "Kind", type: :select, options: ["Alpha", "Beta"]},
          %ProjectAttribute{name: "<b>Notes</b> \"'", type: :text},
          %ProjectAttribute{name: "Seen", type: :date}
        ]
      )

    [kind, notes, seen] = Projects.get_project_attributes(project)

    set = fn media, attr, value ->
      {:ok, media} =
        Material.update_media_attribute(media, attr, %{
          "project_attributes" => %{"0" => %{"id" => attr.name, "value" => value}}
        })

      media
    end

    media_fixture(%{project_id: project.id, attr_description: "first incident"})
    |> set.(kind, "Alpha")
    |> set.(notes, "by the river")

    media_fixture(%{project_id: project.id, attr_description: "second incident"})
    |> set.(kind, "Beta")
    |> set.(notes, "by the river")

    %{project: project, kind: kind.name, notes: notes.name, seen: seen.name}
  end

  defp incidents_path(project, filters, params \\ %{}) do
    "/incidents?" <>
      Plug.Conn.Query.encode(
        Map.merge(
          %{"display" => "cards", "project_id" => project.id, "project_attributes" => filters},
          params
        )
      )
  end

  defp patched_params(view) do
    view |> assert_patch() |> URI.parse() |> Map.get(:query) |> Plug.Conn.Query.decode()
  end

  # The page also lists recent incidents in the global search, so only look at the results
  defp results(view) do
    text =
      view
      |> render()
      |> Floki.parse_document!()
      |> Floki.find(".search-highlighting")
      |> Floki.text()

    Enum.filter(["first incident", "second incident"], &(text =~ &1))
  end

  # The IDs and submitted values of the (non-empty) inputs for the given attribute
  defp inputs(view, attribute_id) do
    article =
      view
      |> render()
      |> Floki.parse_document!()
      |> Floki.find("#project_attr_filter_#{attribute_id}")

    ids = article |> Floki.find("[name]") |> Floki.attribute("id")

    values =
      Floki.attribute(article, "option[selected]", "value") ++
        Floki.attribute(article, "input[name]", "value")

    {ids, values}
  end

  defp remove_filter(view, attribute_id) do
    view
    |> element("#project_attr_filter_#{attribute_id} button[phx-click]")
    |> render_click()
  end

  test "custom attribute filters can be removed", %{
    conn: conn,
    project: project,
    kind: kind,
    notes: notes
  } do
    {:ok, view, _html} =
      live(
        conn,
        incidents_path(
          project,
          %{kind => %{"values" => ["Alpha"]}, notes => %{"text" => "river"}},
          %{"query" => "incident", "page" => "1"}
        )
      )

    assert results(view) == ["first incident"]
    assert {_, ["Alpha"]} = inputs(view, kind)
    assert {_, ["river"]} = inputs(view, notes)

    remove_filter(view, kind)
    params = patched_params(view)
    assert params["project_attributes"] == %{notes => %{"text" => "river"}}
    assert params["query"] == "incident"
    refute Map.has_key?(params, "page")
    assert results(view) == ["first incident", "second incident"]
    assert {_, ["river"]} = inputs(view, notes)

    # Removing a filter that isn't applied does nothing (otherwise its patch would be next)
    remove_filter(view, kind)
    render_click(view, "remove_project_attribute_filter", %{"id" => "garbage"})

    remove_filter(view, notes)
    refute Map.has_key?(patched_params(view), "project_attributes")
    assert {_, []} = inputs(view, notes)
  end

  test "search inputs are only replaced when the filters change outside of the form", %{
    conn: conn,
    project: project,
    kind: kind,
    notes: notes,
    seen: seen
  } do
    path = incidents_path(project, %{kind => %{"values" => ["Alpha"]}})
    {:ok, view, _html} = live(conn, path)
    initial = Map.new([kind, notes, seen], &{&1, elem(inputs(view, &1), 0)})

    # Changing the form must keep its inputs, since the user might still be using them
    view
    |> form("#search-form")
    |> render_change(%{
      "search" => %{"project_attributes" => %{kind => %{"values" => ["Alpha", "Beta"]}}}
    })

    assert patched_params(view)["project_attributes"][kind] == %{"values" => ["Alpha", "Beta"]}
    for {id, ids} <- initial, do: assert({^ids, _} = inputs(view, id))

    # As must refreshing the results, and changing the page
    send(view.pid, {:refresh_data})
    for {id, ids} <- initial, do: assert({^ids, _} = inputs(view, id))

    # But following a link (or using the back button) must reset them, as the browser would
    # otherwise keep and resubmit the old values
    render_patch(view, path)

    for {id, ids} <- initial do
      {new_ids, _} = inputs(view, id)
      assert length(new_ids) == length(ids)
      assert Enum.all?(new_ids, &(&1 not in ids))
    end

    assert {ids, ["Alpha"]} = inputs(view, kind)
    render_patch(view, path <> "&page=2")
    assert {^ids, ["Alpha"]} = inputs(view, kind)
  end

  test "custom attribute filters are dropped when switching projects", %{
    conn: conn,
    user: user,
    project: project,
    kind: kind
  } do
    {:ok, other} =
      Projects.create_project(%{code: "OTHR", name: "Other"}, user,
        default_attributes: [%ProjectAttribute{name: "Place", type: :text}]
      )

    {:ok, view, _html} = live(conn, incidents_path(project, %{kind => %{"values" => ["Alpha"]}}))

    html =
      view |> form("#search-form") |> render_change(%{"search" => %{"project_id" => other.id}})

    params = patched_params(view)
    assert params["project_id"] == other.id
    refute Map.has_key?(params, "project_attributes")
    refute html =~ "project_attr_filter_#{kind}"
    assert html =~ "Place"
  end

  test "malformed custom attribute filters are ignored", %{
    conn: conn,
    project: project,
    kind: kind,
    notes: notes,
    seen: seen
  } do
    for filters <- [
          "string",
          ["list"],
          %{"not-a-uuid" => %{"values" => ["Alpha"]}},
          %{kind => "string"},
          %{kind => ["list"]},
          %{kind => %{"values" => "Alpha"}},
          %{kind => %{"values" => %{"0" => "Alpha"}}},
          %{kind => %{"values" => [%{"a" => "b"}, ["c"]]}},
          %{notes => %{"text" => ["river"]}},
          %{notes => %{"text" => %{"a" => "b"}}},
          %{seen => %{"date_min" => "2024-99-99", "date_max" => ["2024-01-01"]}},
          %{kind => %{"values" => ["\0"]}, notes => %{"text" => "\0"}}
        ] do
      {:ok, view, _html} = live(conn, incidents_path(project, filters))
      assert results(view) == ["first incident", "second incident"]

      view |> form("#search-form") |> render_change(%{"search" => %{"query" => "incident"}})
      assert results(view) == ["first incident", "second incident"]

      assert conn
             |> post(
               String.replace(incidents_path(project, filters), "/incidents", "/export/incidents")
             )
             |> response(200) =~ "first incident"
    end

    assert_raise PlatformWeb.Errors.BadRequest, fn ->
      get(conn, "/incidents?project_attributes[][a]=1&project_attributes[][b]=2")
    end
  end
end
