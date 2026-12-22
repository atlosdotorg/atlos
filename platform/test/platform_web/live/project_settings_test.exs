defmodule PlatformWeb.ProjectSettingsTest do
  use PlatformWeb.ConnCase

  import Phoenix.LiveViewTest
  import Platform.ProjectsFixtures

  alias Platform.Projects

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

    html = submit_options(view, attr, Enum.map(1..512, &"PLATE-#{&1}"))
    assert html =~ "there would be 513"
    assert options(project) == ["A", "B", "NEW"]
  end
end
