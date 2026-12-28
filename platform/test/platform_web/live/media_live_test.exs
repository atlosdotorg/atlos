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
      |> Floki.find("#attr_filter_#{attribute_id}")

    ids = article |> Floki.find("[name]") |> Floki.attribute("id")

    values =
      Floki.attribute(article, "option[selected]", "value") ++
        Floki.attribute(article, "input[name]", "value")

    {ids, values}
  end

  defp remove_filter(view, attribute_id) do
    view
    |> element("#attr_filter_#{attribute_id} button[phx-click]")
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
    render_click(view, "remove_filter", %{"id" => "garbage"})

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

  test "filters show their state, and the picker lists every attribute", %{
    conn: conn,
    project: project,
    kind: kind,
    notes: notes,
    seen: seen
  } do
    {:ok, project} =
      Projects.update_project(project, %{
        "attributes" =>
          (Enum.map(project.attributes, &%{"id" => &1.id}) ++
             [%{"name" => "Detail", "type" => "text", "decorator_for" => kind}])
          |> Enum.with_index()
          |> Map.new(fn {a, i} -> {to_string(i), a} end)
      })

    Memoize.invalidate()

    doc = fn filters ->
      conn
      |> get(incidents_path(project, filters))
      |> html_response(200)
      |> Floki.parse_document!()
    end

    chip = fn doc, id ->
      doc
      |> Floki.find("#attr_filter_#{id} button[aria-haspopup]")
      |> Floki.text()
      |> String.split()
      |> Enum.join(" ")
    end

    d =
      doc.(%{
        kind => %{"values" => ["[Unset]", "Retired option"]},
        seen => %{"date_min" => "2024-01-01"}
      })

    assert chip.(d, kind) == "Kind: None +1"
    assert chip.(d, seen) == "Seen: from 2024-01-01"
    assert chip.(d, notes) =~ "Notes"

    assert Floki.attribute(d, "#attr_filter_#{kind} option", "value") ==
             ["Alpha", "Beta", "[Unset]", "Retired option"]

    assert Floki.attribute(d, "#attr_filter_#{kind} option[selected]", "value") ==
             ["[Unset]", "Retired option"]

    assert "[Unset]" in Floki.attribute(doc.(%{}), "#attr_filter_#{kind} option", "value")

    d = doc.(%{seen => %{"date_min" => "2024-01-01", "date_max" => "2024-02-02"}})

    assert Enum.zip(
             Floki.attribute(d, "#attr_filter_#{seen} input", "name"),
             Floki.attribute(d, "#attr_filter_#{seen} input", "value")
           ) == [
             {"search[project_attributes][#{seen}][date_min]", "2024-01-01"},
             {"search[project_attributes][#{seen}][date_max]", "2024-02-02"}
           ]

    picker = Floki.find(d, "#filter_picker")
    text = Floki.text(picker)
    for label <- ["Kind", "<b>Notes</b> \"'", "Seen", "Kind: Detail"], do: assert(text =~ label)
    assert picker |> Floki.find("button[disabled]") |> Floki.text() =~ "Seen"
    refute picker |> Floki.find("button[disabled]") |> Floki.text() =~ "Notes"

    assert Enum.any?(
             Floki.attribute(picker, "button", "x-show"),
             &(&1 == ~s|"<b>notes</b> \\"'".includes(q.toLowerCase())|)
           )
  end

  test "filters with a differently formatted ID can be removed", %{
    conn: conn,
    project: project,
    kind: kind
  } do
    {:ok, view, _} =
      live(conn, incidents_path(project, %{String.upcase(kind) => %{"values" => ["Alpha"]}}))

    assert results(view) == ["first incident"]
    remove_filter(view, kind)
    assert results(view) == ["first incident", "second incident"]
  end

  test "filters for attributes that can't be shown are not applied", %{
    conn: conn,
    user: user,
    project: project,
    kind: kind,
    notes: notes
  } do
    filters = %{kind => %{"values" => ["Alpha"]}, notes => %{"text" => "river"}}
    both = ["first incident", "second incident"]

    export = fn params ->
      conn |> post("/export/incidents?" <> Plug.Conn.Query.encode(params)) |> response(200)
    end

    # Without a project
    {:ok, view, _html} = live(conn, incidents_path(project, filters, %{"project_id" => ""}))
    assert results(view) == both

    # A filter that is submitted for another project (e.g., typed just before switching)
    {:ok, other} = Projects.create_project(%{code: "OTHER", name: "Other"}, user)
    media_fixture(%{project_id: other.id, attr_description: "first incident"})
    # Memberships are cached briefly
    Memoize.invalidate()
    {:ok, view, _html} = live(conn, incidents_path(other, %{}))

    render_change(view, "validate", %{
      "search" => %{
        "display" => "cards",
        "project_id" => other.id,
        "project_attributes" => %{kind => %{"values" => ["Beta"]}}
      }
    })

    refute Map.has_key?(patched_params(view), "project_attributes")
    assert results(view) == ["first incident"]

    # An attribute that is disabled while the page is open
    {:ok, view, _html} = live(conn, incidents_path(project, filters))
    assert results(view) == ["first incident"]

    {:ok, _} =
      Projects.update_project(Projects.get_project!(project.id), %{
        "attributes" =>
          project.attributes
          |> Enum.with_index()
          |> Map.new(fn {a, i} ->
            {to_string(i), %{"id" => a.id, "enabled" => to_string(a.id != kind)}}
          end)
      })

    Memoize.invalidate()
    send(view.pid, {:refresh_data})
    assert results(view) == both
    refute has_element?(view, "#attr_filter_#{kind}")
    assert {_, ["river"]} = inputs(view, notes)

    csv = export.(%{"project_id" => project.id, "project_attributes" => filters})
    assert csv =~ "first incident"
    assert csv =~ "second incident"
  end

  test "projects are not shown to people who aren't members", %{project: project, kind: kind} do
    conn = log_in_user(build_conn(), Platform.AccountsFixtures.user_fixture())

    for display <- ["cards", "table", "map"] do
      {:ok, view, html} =
        live(
          conn,
          incidents_path(project, %{kind => %{"values" => ["Alpha"]}}, %{"display" => display})
        )

      assert results(view) == []
      for secret <- ["CSTM", "Alpha", "Notes"], do: refute(html =~ secret)
    end
  end

  test "attribute IDs can't inject scripts", %{conn: conn, user: user} do
    id = "'+alert(1)+'"

    assert {:error, _} =
             Projects.create_project(
               %{
                 "code" => "EVIL",
                 "name" => "Evil",
                 "attributes" => %{"0" => %{"id" => id, "name" => "Bad", "type" => "text"}}
               },
               user
             )

    # IDs weren't always validated, so one may already be stored
    {:ok, project} =
      Projects.create_project(%{code: "EVIL", name: "Evil"}, user,
        default_attributes: [%ProjectAttribute{id: id, name: "Bad", type: :text}]
      )

    document =
      conn
      |> get(incidents_path(project, %{}))
      |> html_response(200)
      |> Floki.parse_document!()
      |> Floki.find("#search_filters, #filter_picker")

    expressions =
      for attribute <- ["x-show", "x-on:click", "x-bind:disabled"],
          value <- Floki.attribute(document, "*", attribute),
          value =~ "alert",
          do: value

    refute expressions == []
    for expression <- expressions, do: assert(expression =~ ~s|"'+alert(1)+'"|)
    for expression <- expressions, do: refute(expression =~ "''+alert")
  end

  test "built-in filters show their state, and can be removed", %{conn: conn, project: project} do
    filters = [
      {"status", %{"attr_status" => ["To Do", "[Unset]"]}, "Status: To Do +1"},
      {"geolocation", %{"attr_geolocation" => "1, 2"}, "Geolocation: 1, 2 (10 km)"},
      {"geolocation", %{"attr_geolocation" => "1, 2", "attr_geolocation_radius" => "0.5"},
       "Geolocation: 1, 2 (0.5 km)"},
      {"geolocation", %{"attr_geolocation" => "nowhere"}, "Geolocation: nowhere (10 km)"},
      {"date", %{"attr_date_min" => "2024-01-01", "attr_date_max" => "2024-02-02"},
       "Date: 2024-01-01 \u2013 2024-02-02"},
      {"tags", %{"attr_tags" => ["[Unset]"]}, "Tags: None"},
      {"sensitive", %{"attr_sensitive" => ["Graphic Violence"]}, "Sensitivity: Graphic Violence"}
    ]

    # They are also available without a project
    for {name, params, text} <- filters, project_id <- [project.id, ""] do
      params = Map.merge(params, %{"query" => "incident", "project_id" => project_id})
      {:ok, view, _html} = live(conn, incidents_path(project, %{}, params))
      chip = "#attr_filter_#{name}"

      assert view
             |> element(chip <> " button[aria-haspopup]")
             |> render()
             |> Floki.parse_fragment!()
             |> Floki.text()
             |> String.split()
             |> Enum.join(" ") == text

      assert has_element?(view, "#filter_picker button[disabled]")
      refute has_element?(view, chip <> "[style='display: none']")

      view |> element(chip <> " button[phx-click]") |> render_click()

      assert patched_params(view) ==
               %{"display" => "cards", "project_id" => project_id, "query" => "incident"}

      assert results(view) == ["first incident", "second incident"]
      refute has_element?(view, "#filter_picker button[disabled]")
      assert has_element?(view, chip <> "[style='display: none']")

      # It is no longer applied, so this does nothing (or its patch would be next)
      view |> element(chip <> " button[phx-click]") |> render_click()
    end
  end

  test "the geolocation radius shown is the one that is used", %{conn: conn, project: project} do
    media =
      media_fixture(%{project_id: project.id, attr_description: "first incident by the sea"})

    # About 1.1 km from (0, 0)
    {:ok, _} =
      Material.update_media_attribute(media, Material.Attribute.get_attribute(:geolocation), %{
        "location" => "0.01, 0"
      })

    for {radius, selected, found} <- [
          {nil, "10", true},
          {"5", "5", true},
          {"0.5", "0.5", false}
        ] do
      params = %{"attr_geolocation" => "0, 0", "attr_geolocation_radius" => radius}
      {:ok, view, _html} = live(conn, incidents_path(project, %{}, params))
      assert has_element?(view, "#attr_filter_geolocation option[selected][value='#{selected}']")
      assert results(view) == if(found, do: ["first incident"], else: [])
    end
  end

  test "removed filters are not remembered", %{
    conn: conn,
    user: user,
    project: project,
    kind: kind
  } do
    # Preferences are saved in the background
    saved_filters = fn expected ->
      Enum.reduce_while(1..50, nil, fn _, _ ->
        params = Platform.Accounts.get_user!(user.id).active_incidents_tab_params || %{}

        if Map.get(params, "project_id") == project.id and
             Map.get(params, "project_attributes") == expected,
           do: {:halt, :ok},
           else: {:cont, Process.sleep(20)}
      end)
    end

    {:ok, _, _} = live(conn, incidents_path(project, %{}))
    assert saved_filters.(nil) == :ok

    filters = %{kind => %{"values" => ["Alpha"]}}
    {:ok, view, _html} = live(conn, incidents_path(project, %{}))
    render_patch(view, incidents_path(project, filters))
    assert saved_filters.(filters) == :ok

    remove_filter(view, kind)
    assert saved_filters.(nil) == :ok
  end

  test "blank filters are left out of the URL", %{conn: conn, project: project, notes: notes} do
    {:ok, view, _html} = live(conn, incidents_path(project, %{}))

    view |> form("#search-form") |> render_change(%{"search" => %{"query" => "incident"}})
    refute Map.has_key?(patched_params(view), "project_attributes")

    view
    |> form("#search-form")
    |> render_change(%{"search" => %{"project_attributes" => %{notes => %{"text" => "river"}}}})

    assert patched_params(view)["project_attributes"] == %{notes => %{"text" => "river"}}
  end

  test "long URLs can be opened while logged out", %{project: project, kind: kind} do
    values = for i <- 1..100, do: "Option number #{i}"
    path = incidents_path(project, %{kind => %{"values" => values}})
    assert byte_size(path) > 4096

    conn = get(build_conn(), path)
    assert redirected_to(conn) =~ "/users/log_in"
    assert get_session(conn, :user_return_to) == "/incidents"
  end

  test "the total count doesn't depend on the page", %{conn: conn, project: project} do
    for i <- 1..52,
        do: media_fixture(%{project_id: project.id, attr_description: "extra #{i} incident"})

    for page <- ["1", "2"] do
      {:ok, view, _html} = live(conn, incidents_path(project, %{}, %{"page" => page}))
      assert has_element?(view, "[data-pagination-total-count='54']")
    end

    assert {:ok, _, _} =
             live(conn, incidents_path(project, %{}, %{"page" => "99999999999999999999"}))
  end

  test "exports apply the same filters as the page, and don't log their values", %{
    conn: conn,
    project: project,
    kind: kind,
    notes: notes
  } do
    export = fn params ->
      conn
      |> post(
        "/export/incidents?" <>
          Plug.Conn.Query.encode(Map.put(params, "project_id", project.id))
      )
      |> response(200)
    end

    level = Logger.level()
    Logger.configure(level: :notice)
    on_exit(fn -> Logger.configure(level: level) end)

    log =
      ExUnit.CaptureLog.capture_log(fn ->
        csv =
          export.(%{
            "project_attributes" => %{
              kind => %{"values" => ["Alpha"]},
              notes => %{"text" => "river"}
            }
          })

        assert csv =~ "first incident"
        refute csv =~ "second incident"
      end)

    assert log =~ "bulk_export"
    assert log =~ notes
    refute log =~ "river"
    refute log =~ "Alpha"

    refute export.(%{"only_has_unread_notifications" => "true"}) =~ "first incident"
  end
end
