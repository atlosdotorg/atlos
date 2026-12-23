defmodule PlatformWeb.ProjectsLive.EditTest do
  use PlatformWeb.ConnCase

  import Phoenix.LiveViewTest
  import Platform.ProjectsFixtures

  alias Platform.Projects

  @form "form[phx-submit=save_custom_attributes]"

  setup :register_and_log_in_user

  setup %{conn: conn, user: user} do
    project = project_fixture(%{code: "EDIT"}, owner: user)
    [grouped | _] = project.attributes

    {:ok, project} =
      Projects.update_project(
        project,
        %{attribute_groups: [%{name: "A group", color: "#fb923c", member_ids: [grouped.id]}]},
        user
      )

    {:ok, view, _} = live(conn, "/projects/#{project.id}/edit")
    %{project: project, view: view}
  end

  defp save(view, params) do
    view |> form(@form, project: params) |> render_change()
    view |> form(@form, project: params) |> render_submit()
  end

  # LiveViewTest doesn't unescape the contents of textareas, so we need to pass the options ourselves
  defp options(%{type: :text}), do: %{}
  defp options(attr), do: %{options_json: Jason.encode!(attr.options)}

  defp click(view, event, id \\ nil) do
    id = if id, do: "[phx-value-id='#{id}']", else: ""
    view |> element("[phx-click='#{event}']#{id}") |> render_click()
  end

  defp attributes(project), do: Projects.get_project!(project.id).attributes
  defp groups(project), do: Projects.get_project!(project.id).attribute_groups

  test "editing an attribute doesn't change the others", %{project: project, view: view} do
    for {attr, idx} <- Enum.with_index(project.attributes) do
      before = attributes(project)
      click(view, "open_attr_edit_modal", attr.id)
      save(view, %{attributes: %{idx => Map.put(options(attr), :name, "Renamed #{idx}")}})

      assert attributes(project) == List.replace_at(before, idx, %{attr | name: "Renamed #{idx}"})
    end

    assert groups(project) == project.attribute_groups
  end

  test "editing an attribute's options", %{project: project, view: view} do
    {attr, idx} =
      project.attributes
      |> Enum.with_index()
      |> Enum.find(fn {a, _} -> a.type == :multi_select end)

    click(view, "open_attr_edit_modal", attr.id)
    save(view, %{attributes: %{idx => %{options_json: ~s(["one", "two"])}}})

    assert attributes(project) ==
             List.replace_at(project.attributes, idx, %{attr | options: ["one", "two"]})
  end

  test "adding an attribute", %{project: project, view: view} do
    click(view, "add_attr")
    idx = length(project.attributes)

    view
    |> form(@form, project: %{attributes: %{idx => %{type: "text"}}})
    |> render_change()

    save(view, %{attributes: %{idx => %{name: "Brand new", type: "text"}}})

    {existing, [new]} = Enum.split(attributes(project), idx)
    assert existing == project.attributes
    assert %{name: "Brand new", type: :text, enabled: true, decorator_for: ""} = new
  end

  test "deleting an attribute", %{project: project, view: view} do
    [first | others] = project.attributes
    click(view, "open_attr_edit_modal", first.id)
    click(view, "delete_attr", first.id)
    assert attributes(project) == others
  end

  test "editing and adding groups doesn't change attributes", %{project: project, view: view} do
    [group] = project.attribute_groups
    click(view, "open_group_edit_modal", group.id)
    save(view, %{attribute_groups: %{0 => %{name: "Renamed group"}}})
    assert groups(project) == [%{group | name: "Renamed group"}]

    click(view, "add_attr_group")
    save(view, %{attribute_groups: %{1 => %{name: "Another group"}}})
    assert [%{name: "Renamed group"}, %{name: "Another group"}] = groups(project)
    assert attributes(project) == project.attributes
  end

  test "enabling a decorator doesn't change other attributes", %{project: project, view: view} do
    click(view, "edit_decorators")
    # The first missing decorator comes after the existing attributes
    idx = length(project.attributes)
    [first | _] = project.attributes

    view
    |> form(@form, project: %{attributes: %{idx => %{enabled: true}}})
    |> render_change()

    save(view, %{
      attributes: %{
        idx => %{enabled: true, name: "Confidence", options_json: ~s(["High", "Low"])}
      }
    })

    {existing, decorators} = Enum.split(attributes(project), idx)
    assert existing == project.attributes

    assert %{name: "Confidence", options: ["High", "Low"], type: :select, enabled: true} =
             Enum.find(decorators, &(&1.decorator_for == first.id))

    # Editing a regular attribute doesn't change the decorators
    before = attributes(project)
    click(view, "open_attr_edit_modal", first.id)
    save(view, %{attributes: %{0 => Map.put(options(first), :description, "Changed")}})
    assert attributes(project) == [%{first | description: "Changed"} | tl(before)]
  end
end
