defmodule Platform.ProjectAttributesConcurrencyTest do
  # These need separate database connections that see each other's committed data, so
  # they run outside of the sandbox's transaction (and hence can't be async).
  use ExUnit.Case, async: false

  import Ecto.Query
  import Platform.ProjectsFixtures

  alias Ecto.Adapters.SQL.Sandbox
  alias Platform.Material
  alias Platform.Material.{Attribute, Media}
  alias Platform.Projects
  alias Platform.Projects.Project
  alias Platform.Repo

  setup do
    project =
      Sandbox.unboxed_run(Repo, fn ->
        {:ok, project} =
          Projects.update_project(project_fixture(), %{
            "attributes" => %{
              "0" => %{
                "name" => "License Plates",
                "type" => "multi_select",
                "options_json" => ~s(["A"]),
                "allow_user_defined_options" => "true"
              }
            }
          })

        project
      end)

    on_exit(fn ->
      Sandbox.unboxed_run(Repo, fn ->
        Repo.delete_all(from(m in Media, where: m.project_id == ^project.id))
        Repo.delete_all(from(p in Project, where: p.id == ^project.id))
      end)
    end)

    %{project: project, attr_id: hd(project.attributes).id}
  end

  defp create_media(project, attr_id, value) do
    {:ok, media} =
      Material.create_media(%{
        "attr_description" => "some description",
        "attr_sensitive" => ["Not Sensitive"],
        "project_id" => project.id,
        "project_attributes" => %{"0" => %{"id" => attr_id, "value" => value}}
      })

    media
  end

  defp run_concurrently(funs) do
    funs
    |> Enum.map(fn fun -> Task.async(fn -> Sandbox.unboxed_run(Repo, fun) end) end)
    |> Task.await_many(30_000)
  end

  defp vocabulary(project) do
    Sandbox.unboxed_run(Repo, fn -> hd(Projects.get_project!(project.id).attributes).options end)
  end

  test "transactions that have already inserted incidents don't deadlock", %{
    project: project,
    attr_id: attr_id
  } do
    test = self()

    tasks =
      for value <- ["X", "Y"] do
        Task.async(fn ->
          Sandbox.unboxed_run(Repo, fn ->
            Repo.transaction(fn ->
              # Nothing new, but it does lock the project because of the foreign key
              create_media(project, attr_id, ["A"])
              send(test, :inserted)
              receive do: (:continue -> :ok)
              create_media(project, attr_id, [value])
            end)
          end)
        end)
      end

    for _ <- tasks, do: assert_receive(:inserted, 5000)
    for task <- tasks, do: send(task.pid, :continue)

    assert [{:ok, _}, {:ok, _}] = Task.await_many(tasks, 30_000)
    assert Enum.sort(vocabulary(project)) == ["A", "X", "Y"]
  end

  test "concurrent edits, imports, and settings saves don't lose values", %{
    project: project,
    attr_id: attr_id
  } do
    [media | _] =
      all_media =
      Sandbox.unboxed_run(Repo, fn ->
        for _ <- 1..4, do: create_media(project, attr_id, ["A"])
      end)

    attribute = Attribute.get_attribute(attr_id, project: project, exclude_options: true)
    assert media.project_id == project.id

    edits =
      for {media, i} <- Enum.with_index(all_media) do
        fn ->
          for j <- 1..5 do
            {:ok, _} =
              Material.update_media_attribute(media, attribute, %{
                "project_attributes" => %{"0" => %{"id" => attr_id, "value" => ["E-#{i}-#{j}"]}}
              })
          end
        end
      end

    creations =
      for i <- 1..2,
          do: fn -> for j <- 1..5, do: create_media(project, attr_id, ["C-#{i}-#{j}"]) end

    # The owner keeps saving from a page that was loaded before all of this
    saves = [
      fn ->
        for i <- 1..10 do
          {:ok, _} =
            Projects.update_project(project, %{
              attributes: Enum.map(project.attributes, &Map.from_struct(%{&1 | ordering: i}))
            })
        end
      end
    ]

    run_concurrently(edits ++ creations ++ saves)

    expected =
      ["A"] ++
        for(i <- 0..3, j <- 1..5, do: "E-#{i}-#{j}") ++
        for(i <- 1..2, j <- 1..5, do: "C-#{i}-#{j}")

    assert Enum.sort(vocabulary(project)) == Enum.sort(expected)
  end
end
