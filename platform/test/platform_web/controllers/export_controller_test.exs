defmodule PlatformWeb.ExportControllerTest do
  use PlatformWeb.ConnCase, async: true

  import Platform.AccountsFixtures
  import Platform.MaterialFixtures
  import Platform.ProjectsFixtures

  alias Platform.Material
  alias Platform.Projects
  alias Platform.Updates

  setup :register_and_log_in_user

  defp version_fixture(media, url, attrs \\ %{}) do
    {:ok, version} = Material.create_media_version(media, %{source_url: url})
    {:ok, version} = Material.update_media_version(version, attrs)
    version
  end

  defp set_custom_value(media, project, name, value) do
    attribute = Enum.find(project.attributes, &(&1.name == name))

    values =
      Enum.map(media.project_attributes, fn item ->
        Ecto.Changeset.change(item, if(item.id == attribute.id, do: [value: value], else: []))
      end)

    media
    |> Ecto.Changeset.change(project_attributes: values)
    |> Platform.Repo.update!()
  end

  defp set_inserted_at(media, date) do
    media
    |> Ecto.Changeset.change(inserted_at: NaiveDateTime.new!(date, ~T[00:00:00]))
    |> Platform.Repo.update!()
  end

  defp export_csv(conn, params \\ %{}) do
    conn = post(conn, "/export/incidents", params)

    [header | rows] = [response(conn, 200)] |> CSV.decode!() |> Enum.to_list()

    {header, Enum.map(rows, &Map.new(Enum.zip(header, &1)))}
  end

  describe "POST /export/incidents" do
    test "exports the incidents of several projects, in order", %{conn: conn, user: user} do
      first = project_fixture(%{name: "First"}, owner: user)
      second = project_fixture(%{name: "Second"}, owner: user)
      hidden_project = project_fixture(%{name: "Hidden"})

      old =
        media_fixture(%{project_id: first.id, attr_description: "the old one"})
        |> set_inserted_at(~D[2024-01-01])

      new =
        media_fixture(%{
          project_id: second.id,
          attr_description: "=the new, \"quoted\" oné",
          attr_tags: ["a", "b"]
        })
        |> set_inserted_at(~D[2024-01-02])

      media_fixture(%{project_id: hidden_project.id})
      {:ok, _} = media_fixture(%{project_id: first.id}) |> Material.update_media(%{deleted: true})

      attribute = hd(first.attributes)
      set_custom_value(old, first, attribute.name, ["x", "y"])

      version_fixture(old, "https://example.com/1")
      version_fixture(old, "https://example.com/hidden", %{visibility: :hidden})
      version_fixture(old, "https://example.com/2")

      {header, rows} = export_csv(conn)

      assert Enum.map(rows, & &1["slug"]) == [new.slug, old.slug]
      assert [%{"description" => "'=the new, \"quoted\" oné", "tags" => "a, b"}, old_row] = rows

      assert old_row["description"] == "the old one"
      assert old_row["sensitive"] == "Graphic Violence"
      assert old_row["source_1"] == "https://example.com/1"
      assert old_row["source_2"] == "https://example.com/2"
      assert old_row[attribute.name] == "x, y"

      assert Enum.take(header, 5) == ~w(slug inserted_at updated_at latitude longitude)
      refute "source_3" in header
      refute "geolocation" in header
      refute "project_attributes" in header
    end

    test "contains all incidents if there are more than fit in one batch", context do
      %{conn: conn, user: user} = context
      project = project_fixture(%{}, owner: user)
      now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

      entries =
        for i <- 1..120 do
          %{
            slug: "BATCH-#{i}",
            attr_description: "number #{i}",
            project_id: project.id,
            inserted_at: NaiveDateTime.add(now, -i, :second),
            updated_at: now
          }
        end

      Platform.Repo.insert_all(Material.Media, entries)

      {_header, rows} = export_csv(conn, %{"project_id" => project.id})
      assert Enum.map(rows, & &1["slug"]) == Enum.map(1..120, &"BATCH-#{&1}")
    end

    test "is empty if nothing matches", %{conn: conn} do
      assert conn |> post("/export/incidents", %{"query" => "nothing"}) |> response(200) == ""
    end

    test "doesn't reveal assignees to data-only viewers" do
      media = media_fixture()

      [viewer, editor] =
        for role <- [:data_only_viewer, :editor] do
          user = user_fixture()

          project_membership_fixture(%{
            project_id: media.project_id,
            username: user.username,
            role: role
          })

          user
        end

      Platform.Repo.insert!(%Material.MediaAssignment{media_id: media.id, user_id: editor.id})

      assert {_, [%{"assignments" => ""}]} = build_conn() |> log_in_user(viewer) |> export_csv()

      assert {_, [%{"assignments" => assignees}]} =
               build_conn() |> log_in_user(editor) |> export_csv()

      assert assignees == editor.username
    end
  end

  describe "POST /export/full" do
    defp full_export_files(conn, project) do
      conn = post(conn, "/export/full", %{"project_id" => project.id})
      {:ok, files} = conn |> response(200) |> :zip.unzip([:memory])

      Map.new(files, fn {name, contents} ->
        [_root, name] = name |> to_string() |> String.split("/", parts: 2)
        {name, contents}
      end)
    end

    test "contains the project, its incidents, their updates and versions", context do
      %{conn: conn, user: user} = context
      project = project_fixture(%{code: "FULL"}, owner: user)

      [media, other] =
        for description <- ["the first", "the second"] do
          media_fixture(%{project_id: project.id, attr_description: description})
        end

      version = version_fixture(media, "https://example.com/1")
      removed = version_fixture(media, "https://example.com/2", %{visibility: :removed})

      {:ok, _} =
        media
        |> Updates.change_from_comment(user, %{"explanation" => "a comment"})
        |> Updates.create_update_from_changeset()

      files = full_export_files(conn, project)
      name = Material.Media.slug_to_display(Material.get_media!(media.id))
      other_name = Material.Media.slug_to_display(Material.get_media!(other.id))

      assert files |> Map.keys() |> Enum.sort() ==
               Enum.sort([
                 "README.txt",
                 "project.json",
                 "#{name}/metadata.json",
                 "#{name}/updates.json",
                 "#{name}/#{name}-#{version.scoped_id}/metadata.json",
                 "#{name}/#{name}-#{removed.scoped_id}/metadata.json",
                 "#{other_name}/metadata.json",
                 "#{other_name}/updates.json"
               ])

      assert files["project.json"] == Jason.encode!(Projects.get_project!(project.id))

      # Reusing the encoded project must not change the result
      for {name, id} <- [{name, media.id}, {other_name, other.id}] do
        assert files["#{name}/metadata.json"] == Jason.encode!(Material.get_media!(id))
      end

      assert [%{"explanation" => "a comment", "type" => "comment"}] =
               Jason.decode!(files["#{name}/updates.json"])

      assert files["#{other_name}/updates.json"] == "[]"
    end

    test "is only available to managers and owners", %{conn: conn, user: user} do
      media = media_fixture(%{}, for_user: user)

      assert_error_sent 401, fn ->
        post(conn, "/export/full", %{"project_id" => media.project_id})
      end
    end
  end
end
