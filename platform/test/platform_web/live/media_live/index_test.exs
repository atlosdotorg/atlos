defmodule PlatformWeb.MediaLive.IndexTest do
  use PlatformWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Platform.MaterialFixtures

  alias Platform.Material

  setup :register_and_log_in_user

  setup %{user: user} do
    media = media_fixture(%{attr_description: "a plain description"}, for_user: user)

    other = media_fixture(%{attr_description: "with **bold** text", project_id: media.project_id})

    %{media: media, other: other}
  end

  # The selector of an incident's value in the table. Cells don't identify their attribute themselves.
  defp cell(view, media, attribute) do
    column =
      view
      |> render()
      |> Floki.parse_document!()
      |> Floki.find("table.sticky-headers th")
      |> Enum.find_index(&(Floki.attribute(&1, "data-attribute") == [to_string(attribute)]))

    "#table-row-#{media.slug} > td:nth-child(#{column + 1})"
  end

  test "table view shows each incident, and updates the row that was edited", context do
    %{conn: conn, media: media, other: other} = context

    {:ok, view, _html} = live(conn, "/incidents?display=table&project_id=#{media.project_id}")

    assert has_element?(view, cell(view, media, "description"), "a plain")
    assert has_element?(view, cell(view, other, "description") <> " strong", "bold")

    {:ok, updated} = Material.update_media(media, %{attr_description: "an edited description"})
    send(view.pid, {:end_attribute_edit, updated})

    assert has_element?(view, cell(view, media, "description"), "an edited")
    assert has_element?(view, cell(view, other, "description") <> " strong", "bold")
  end

  test "table view shows every type of value, including decorators", context do
    %{conn: conn, media: media} = context
    select = Ecto.UUID.generate()
    multi = Ecto.UUID.generate()
    decorator = Ecto.UUID.generate()

    project = Platform.Projects.get_project!(media.project_id)

    {:ok, _} =
      Platform.Projects.update_project(project, %{
        "attributes" => [
          %{
            "id" => select,
            "name" => "Select",
            "type" => "select",
            "options_json" => ~s(["<One>", "Two"])
          },
          %{
            "id" => multi,
            "name" => "Multi",
            "type" => "multi_select",
            "options_json" => ~s(["A", "B", "C"])
          },
          %{
            "id" => decorator,
            "name" => "Confidence",
            "type" => "select",
            "options_json" => ~s(["High", "Low"]),
            "decorator_for" => select
          }
        ]
      })

    # Projects are cached for a few seconds
    Memoize.invalidate(Platform.Projects)

    value = &%{id: &1, project_id: media.project_id, value: &2}

    %{media | project_attributes: []}
    |> Ecto.Changeset.change(
      attr_status: "In Progress",
      attr_sensitive: ["Graphic Violence"],
      attr_geolocation: %Geo.Point{coordinates: {30.5, 50.25}, srid: 4326},
      attr_date: ~D[2024-03-02]
    )
    |> Ecto.Changeset.put_embed(:project_attributes, [
      value.(select, "<One>"),
      value.(multi, ["A", "B", "C"]),
      value.(decorator, "High")
    ])
    |> Platform.Repo.update!()

    {:ok, view, _html} = live(conn, "/incidents?display=table&project_id=#{media.project_id}")

    text = fn name ->
      view
      |> element(cell(view, media, name))
      |> render()
      |> Floki.parse_fragment!()
      |> Floki.text(sep: " ")
      |> String.split()
      |> Enum.join(" ")
    end

    assert text.(select) == "<One> Confidence: High"
    assert text.(multi) == "A + 2"
    assert text.("status") == "In Progress"
    assert text.("sensitive") == "Graphic Violence"
    assert text.("geolocation") =~ "50.25"
    assert text.("date") == "02 March 2024"
    assert text.("tags") == "—"
  end

  test "table view shows plain, long, and formatted text", context do
    %{conn: conn, media: media} = context

    for {description, expected} <- [
          {"Plain, simple text (really)", "Plain, simple text (really)"},
          {"this < that & more", "this < that & more"},
          {"<script>alert(1)</script>", "alert(1)"},
          {"with **bold** text", "with bold text"},
          {"two\nlines", "twolines"},
          {String.duplicate("word ", 40), String.duplicate("word ", 15) <> "wo…"}
        ] do
      {:ok, _} = Material.update_media(media, %{attr_description: description})
      {:ok, view, _html} = live(conn, "/incidents?display=table&project_id=#{media.project_id}")

      html = view |> element(cell(view, media, "description")) |> render()
      refute html =~ "<script"

      text = html |> Floki.parse_fragment!() |> Floki.text() |> String.split() |> Enum.join(" ")
      assert text == expected
    end
  end

  test "every row in the table has the same columns as the header", context do
    %{conn: conn, media: media, other: other} = context
    {:ok, view, _html} = live(conn, "/incidents?display=table&project_id=#{media.project_id}")

    table = view |> render() |> Floki.parse_document!() |> Floki.find("table.sticky-headers")

    # The EditableTable hook relies on this to determine which value was clicked
    header =
      table
      |> Floki.find("thead th")
      |> Enum.map(&(Floki.attribute(&1, "data-attribute") != []))

    assert Enum.any?(header)

    for %{slug: slug} <- [media, other] do
      cells = Floki.find(table, "#table-row-#{slug} > td")
      assert header == Enum.map(cells, &("table-cell-value" in Floki.attribute(&1, "class")))
    end
  end

  test "opens the editor when a cell in the table is clicked", %{conn: conn, media: media} do
    {:ok, view, _html} = live(conn, "/incidents?display=table&project_id=#{media.project_id}")

    refute has_element?(view, "#attr_description-attribute-form")

    # See the EditableTable hook
    assert has_element?(view, "#table-row-#{media.slug}[data-media-id='#{media.id}']")
    assert has_element?(view, cell(view, media, "description"), "a plain description")

    view
    |> element("#media-list-table-body")
    |> render_hook("edit_attribute", %{"attribute" => "description", "media-id" => media.id})

    assert has_element?(view, "#attr_description-attribute-form", "a plain description")
  end

  test "maps show incidents once connected", %{conn: conn, media: media, other: other} do
    media
    |> Ecto.Changeset.change(attr_geolocation: %Geo.Point{coordinates: {30.5, 50.25}, srid: 4326})
    |> Platform.Repo.update!()

    for path <- [
          "/incidents?display=map&project_id=#{media.project_id}",
          "/projects/#{media.project_id}/map"
        ] do
      disconnected_html = conn |> get(path) |> html_response(200)
      refute disconnected_html =~ ~r"<map-events[^>]* data="

      {:ok, view, _html} = live(conn, path)

      connected_html = view |> element("map-events") |> render()
      assert connected_html =~ media.slug
      assert connected_html =~ "30.5,50.25"
      refute connected_html =~ other.slug
    end
  end

  describe "bulk actions" do
    defp bulk(view, event, selection, params) do
      render_click(view, event, Map.put(params, "selection", Jason.encode!(selection)))
      render_async(view, 5_000)
    end

    defp reload(media), do: Platform.Repo.get!(Material.Media, media.id)

    test "apply a tag to the selected incidents, keeping their current tags", context do
      %{conn: conn, media: media, other: other} = context

      # Only managers can edit tags
      {:ok, _} =
        Platform.Projects.get_project_membership_by_user_and_project_id(
          context.user,
          media.project_id
        )
        |> Platform.Projects.update_project_membership(%{role: :manager})

      # Memberships are cached for a few seconds
      Memoize.invalidate(Platform.Projects)

      {:ok, view, _html} = live(conn, "/incidents?display=table&project_id=#{media.project_id}")

      # Someone else adds a tag after the page was loaded
      {:ok, _} = Material.update_media(media, %{attr_tags: ["theirs"]})

      html = bulk(view, "bulk_apply_tag", [media.id], %{"tag" => "ours"})
      assert html =~ "Applied the tag ours."

      assert reload(media).attr_tags == ["theirs", "ours"]
      assert reload(other).attr_tags == nil

      assert [update] = Platform.Updates.get_updates_for_media(media)
      assert update.user_id == context.user.id
    end

    test "select all covers the matching incidents that the user can see", context do
      %{conn: conn, media: media, other: other} = context
      hidden = media_fixture(%{project_id: media.project_id, attr_restrictions: ["Hidden"]})
      deleted = media_fixture(%{project_id: media.project_id, deleted: true})
      inaccessible = media_fixture()
      completed = media_fixture(%{project_id: media.project_id, attr_status: "In Progress"})

      {:ok, view, _html} = live(conn, "/incidents?display=table&attr_status[]=To+Do")
      bulk(view, "bulk_apply_status", %{"all" => true}, %{"status" => "Ready for Review"})

      for m <- [media, other], do: assert(reload(m).attr_status == "Ready for Review")
      for m <- [hidden, deleted, inaccessible], do: assert(reload(m).attr_status == "To Do")
      assert reload(completed).attr_status == "In Progress"
    end

    test "ignore incidents that aren't on the page or are no longer visible", context do
      %{conn: conn, media: media, other: other} = context
      inaccessible = media_fixture()
      {:ok, view, _html} = live(conn, "/incidents?display=table&project_id=#{media.project_id}")

      {:ok, _} = Material.update_media(other, %{attr_restrictions: ["Hidden"]})

      html =
        bulk(view, "bulk_apply_status", [media.id, other.id, inaccessible.id], %{
          "status" => "In Progress"
        })

      assert html =~ ~r/1\s+incident was\s+modified, and\s+1\s+incident was\s+skipped/
      assert reload(media).attr_status == "In Progress"
      assert reload(other).attr_status == "To Do"
      assert reload(inaccessible).attr_status == "To Do"
    end

    test "keep showing the result when the incidents are refreshed", context do
      %{conn: conn, media: media} = context
      {:ok, view, _html} = live(conn, "/incidents?display=table&project_id=#{media.project_id}")

      html = bulk(view, "bulk_apply_status", [media.id], %{"status" => "In Progress"})
      assert html =~ "Status set to In Progress."

      send(view.pid, {:refresh_data})
      assert render(view) =~ "Status set to In Progress."
    end

    test "copy incidents to another project", %{conn: conn, media: media, user: user} do
      # In tests, emails are delivered as messages to the process that sends them (i.e., the LiveView)
      user
      |> Ecto.Changeset.change(send_mention_notification_emails: false)
      |> Platform.Repo.update!()

      destination = Platform.ProjectsFixtures.project_fixture()

      {:ok, _} =
        Platform.Projects.create_project_membership(%{
          project_id: destination.id,
          username: user.username,
          role: :owner
        })

      {:ok, _} = Material.update_media(media, %{attr_tags: ["a tag"]})

      {:ok, _} =
        Material.create_media_version(media, %{
          upload_type: :direct,
          status: :pending,
          source_url: "https://example.com/a"
        })

      {:ok, view, _html} = live(conn, "/incidents?display=table&project_id=#{media.project_id}")
      bulk(view, "bulk_copy_to_project", [media.id], %{"project-id" => destination.id})

      assert [copy] =
               Platform.Repo.all(Material.Media)
               |> Enum.filter(&(&1.project_id == destination.id))
               |> Platform.Repo.preload(:versions)

      assert copy.slug != media.slug
      assert copy.attr_description == media.attr_description
      assert copy.attr_tags == ["a tag"]
      assert [%{source_url: "https://example.com/a"}] = copy.versions
    end
  end
end
