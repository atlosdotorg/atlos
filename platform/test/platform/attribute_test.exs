defmodule Platform.AttributeTest do
  use Platform.DataCase, async: true

  import Platform.ProjectsFixtures

  alias Platform.Material.Attribute
  alias Platform.Projects.ProjectAttribute

  @id "11111111-1111-1111-1111-111111111111"

  defp with_attribute(project, attrs) do
    attribute =
      struct!(%ProjectAttribute{id: @id, name: "A", type: :text, description: ""}, attrs)

    %{project | attributes: [attribute]}
  end

  defp label(project), do: Attribute.get_attribute(@id, project: project).label

  defp cached_indexes(project_id) do
    Enum.count(Process.get(), fn {key, _} ->
      is_tuple(key) and elem(key, 0) == Attribute and project_id in Tuple.to_list(key)
    end)
  end

  test "edits within the same second (equal updated_at) are visible" do
    project = project_fixture()

    assert label(with_attribute(project, name: "Before")) == "Before"

    after_edit = with_attribute(project, name: "After")
    assert label(after_edit) == "After"
    assert Enum.any?(Attribute.attributes(project: after_edit), &(&1.label == "After"))

    disabled = with_attribute(project, enabled: false)
    assert Attribute.get_attribute(@id, project: disabled) == nil

    decorator = with_attribute(project, decorator_for: "status")
    assert Enum.map(Attribute.get_children(:status, project: decorator), & &1.name) == [@id]
    assert Attribute.get_children(:status, project: after_edit) == []
  end

  test "same-second edits saved through the Projects context are visible" do
    project = project_fixture()
    [first | _] = project.attributes

    # Two saves in the same second are indistinguishable by `updated_at`.
    for name <- ["First edit", "Second edit"] do
      {:ok, updated} =
        Platform.Projects.update_project(project, %{
          "attributes" => %{"0" => %{"id" => first.id, "name" => name}}
        })

      updated = %{updated | updated_at: project.updated_at}
      assert Attribute.get_attribute(first.id, project: updated).label == name
    end
  end

  test "only one index is cached per project, however often it is edited" do
    project = project_fixture()

    for i <- 1..20 do
      edited = %{
        with_attribute(project, name: "Edit #{i}")
        | updated_at: NaiveDateTime.add(project.updated_at, i)
      }

      assert label(edited) == "Edit #{i}"
    end

    assert cached_indexes(project.id) == 1
  end

  test "projects do not share cached attributes" do
    a = with_attribute(project_fixture(), name: "In A")
    b = with_attribute(project_fixture(), name: "In B")

    assert {label(a), label(b), label(a)} == {"In A", "In B", "In A"}
    assert Attribute.get_attribute(@id) == nil
  end

  test "attribute names are unique, so lookups by name are unambiguous" do
    names = Attribute.attributes() |> Enum.map(&to_string(&1.name))
    assert names == Enum.uniq(names)
  end
end
