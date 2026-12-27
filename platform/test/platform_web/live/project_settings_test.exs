defmodule PlatformWeb.ProjectSettingsTest do
  use PlatformWeb.ConnCase

  import Phoenix.LiveViewTest
  import Platform.ProjectsFixtures

  alias Platform.Projects

  @max Platform.Projects.ProjectAttribute.max_options()

  setup [:register_and_log_in_user]

  setup %{user: user} do
    {:ok, project} =
      Projects.update_project(project_fixture(%{}, owner: user), %{
        "attributes" => %{
          "0" => %{
            "name" => "License Plates",
            "type" => "multi_select",
            "options_json" => ~s(["A", "B"]),
            "allow_user_defined_options" => "true"
          }
        }
      })

    %{project: project, attr: hd(project.attributes)}
  end

  defp submit_options(view, attr, options) do
    view
    |> element(~s([phx-click="open_attr_edit_modal"][phx-value-id="#{attr.id}"]))
    |> render_click()

    view
    |> form(~s(form[phx-submit="save_custom_attributes"]), %{
      "project" => %{"attributes" => %{"0" => %{"options_json" => Jason.encode!(options)}}}
    })
    |> render_submit()
  end

  defp options(project), do: hd(Projects.get_project!(project.id).attributes).options

  test "saving a page that was opened before a value was added keeps the value", %{
    conn: conn,
    project: project,
    attr: attr
  } do
    {:ok, view, _html} = live(conn, "/projects/#{project.id}/edit")

    {:ok, :ok} =
      Platform.Repo.transaction(fn ->
        Projects.absorb_attribute_values(project.id, [{attr.id, ["NEW"], []}])
      end)

    submit_options(view, attr, ["B", "C"])
    assert options(project) == ["B", "C", "NEW"]

    # The page has now caught up, so the owner can remove it
    submit_options(view, attr, ["B"])
    assert options(project) == ["B"]
  end

  test "shows an error if the options no longer fit", %{conn: conn, project: project, attr: attr} do
    {:ok, view, _html} = live(conn, "/projects/#{project.id}/edit")

    {:ok, :ok} =
      Platform.Repo.transaction(fn ->
        Projects.absorb_attribute_values(project.id, [{attr.id, ["NEW"], []}])
      end)

    html = submit_options(view, attr, Enum.map(1..@max, &"PLATE-#{&1}"))
    assert html =~ "there would be #{@max + 1}"
    assert options(project) == ["A", "B", "NEW"]
  end

  test "shows how full the option list is", %{conn: conn, project: project, attr: attr} do
    edit = fn ->
      {:ok, view, _html} = live(conn, "/projects/#{project.id}/edit")

      view
      |> element(~s([phx-click="open_attr_edit_modal"][phx-value-id="#{attr.id}"]))
      |> render_click()
    end

    html = edit.()
    assert html =~ "2 of 2,000 options used"
    refute html =~ "Once the list is full"

    {:ok, :ok} =
      Platform.Repo.transaction(fn ->
        Projects.absorb_attribute_values(project.id, [
          {attr.id, Enum.map(1..1700, &"PLATE-#{&1}"), []}
        ])
      end)

    html = edit.()
    assert html =~ "1,702 of 2,000 options used"
    assert html =~ "Once the list is full"
  end

  describe "bulk import" do
    defp publish(conn, project, before_publish) do
      {:ok, view, _html} = live(conn, "/projects/#{project.id}/edit")

      csv =
        "description,sensitive,status,license plates\n" <>
          "first incident,Not Sensitive,To Do,A\n" <>
          "second incident,Not Sensitive,To Do,NEW\n"

      html =
        view
        |> file_input("#upload-form", :bulk_upload, [
          %{name: "import.csv", content: csv, type: "text/csv"}
        ])
        |> render_upload("import.csv")

      assert html =~ "Found 2 incidents."
      before_publish.()

      view |> element(~s(button[phx-click="publish"])) |> render_click()
      wait_for_import(view)
    end

    defp wait_for_import(view, attempts \\ 100) do
      html = render(view)

      if html =~ "Your import has begun!" and attempts > 0 do
        Process.sleep(50)
        wait_for_import(view, attempts - 1)
      else
        html
      end
    end

    defp descriptions(project),
      do:
        Platform.Material.list_media()
        |> Enum.filter(&(&1.project_id == project.id))
        |> Enum.map(& &1.attr_description)

    test "says when everything was imported", %{conn: conn, project: project} do
      assert publish(conn, project, fn -> :ok end) =~ "Imported 2 of 2 incidents."
      assert length(descriptions(project)) == 2
    end

    test "shows the rows that were refused after the preview", %{
      conn: conn,
      project: project,
      attr: attr
    } do
      close = fn ->
        {:ok, _} =
          Projects.update_project(project, %{
            attributes: [Map.from_struct(%{attr | allow_user_defined_options: false})]
          })
      end

      html = ExUnit.CaptureLog.with_log(fn -> publish(conn, project, close) end) |> elem(0)

      assert html =~ "Imported 1 of 2 incidents."
      assert html =~ "Row 2"
      refute html =~ "Row 1"
      assert html =~ "no longer allows new values"
      assert descriptions(project) == ["first incident"]
    end
  end
end
