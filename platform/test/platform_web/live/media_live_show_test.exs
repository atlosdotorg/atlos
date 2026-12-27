defmodule PlatformWeb.MediaLive.ShowTest do
  # Not async: the rearchive test briefly changes the MIX_ENV environment variable.
  use PlatformWeb.ConnCase, async: false

  import Phoenix.LiveViewTest
  import Platform.AccountsFixtures
  import Platform.MaterialFixtures
  import Platform.ProjectsFixtures

  alias Platform.Material
  alias Platform.Projects

  setup do
    # With archival disabled, the archiver job just marks direct uploads as complete.
    project = project_fixture(%{source_material_archival_enabled: false})
    media = media_fixture(%{project_id: project.id})

    {:ok, project: project, media: media}
  end

  defp member(project, role) do
    user = user_fixture()

    {:ok, _} =
      Projects.create_project_membership(%{
        project_id: project.id,
        username: user.username,
        role: role
      })

    user
  end

  defp version(media, attrs \\ %{}) do
    {:ok, version} =
      Material.create_media_version(
        media,
        Enum.into(attrs, %{
          upload_type: :direct,
          status: :complete,
          source_url: "https://example.com/source"
        })
      )

    version
  end

  defp open(conn, user, media) do
    {:ok, view, _html} = conn |> log_in_user(user) |> live("/incidents/#{media.slug}")
    view
  end

  defp set_visibility(view, version, state),
    do: render_click(view, "set_media_visibility", %{"version" => version.id, "state" => state})

  defp rearchive(view, version),
    do: render_click(view, "rearchive_media_version", %{"version" => version.id})

  # The LiveView process crashes when an event handler raises.
  defp assert_unauthorized(fun) do
    Process.flag(:trap_exit, true)
    {{exception, _stacktrace}, _call} = catch_exit(fun.())
    assert exception.__struct__ == PlatformWeb.Errors.Unauthorized
  end

  defp visibility(version), do: Material.get_media_version!(version.id).visibility
  defp status(version), do: Material.get_media_version!(version.id).status

  # Outside of the test environment, `Material.rearchive_media_version/1` enqueues a real job.
  defp with_rearchival_enabled(_context) do
    System.put_env("MIX_ENV", "rearchive_test")
    on_exit(fn -> System.put_env("MIX_ENV", "test") end)
  end

  describe "uploading media" do
    defp upload(view, name, type) do
      form = "form[id^=media-upload-]"

      view
      |> file_input(form, :media_upload, [
        %{name: name, content: "just some text", type: type}
      ])
      |> render_upload(name)

      view
      |> form(form, media_version: %{source_url: "https://example.com/upload"})
      |> render_submit()
    end

    defp await_upload(view, attempts \\ 100) do
      html = render(view)

      cond do
        html =~ "Atlos will archive and process" or html =~ "Unable to process" -> html
        attempts == 0 -> flunk("The upload did not finish")
        true -> Process.sleep(20) && await_upload(view, attempts - 1)
      end
    end

    test "adds a version with the uploaded file", %{conn: conn, project: project, media: media} do
      user = member(project, :editor)
      {:ok, view, _} = conn |> log_in_user(user) |> live("/incidents/#{media.slug}/upload")

      upload(view, "notes.txt", "text/plain")
      assert await_upload(view) =~ "Atlos will archive and process"

      assert [version] = Material.get_media!(media.id).versions
      assert version.upload_type == :user_provided
      assert version.source_url == "https://example.com/upload"
      assert [%{mime_type: "text/plain", file_size: 14}] = version.artifacts

      assert [%{type: :upload_version, user_id: user_id}] = Material.get_media!(media.id).updates
      assert user_id == user.id
    end

    test "fails if the project was archived in the meantime", %{
      conn: conn,
      project: project,
      media: media
    } do
      {:ok, view, _} =
        conn |> log_in_user(member(project, :editor)) |> live("/incidents/#{media.slug}/upload")

      {:ok, _} = Projects.update_project_active(project, false)
      # Projects are cached for a few seconds
      Memoize.invalidate(Projects)

      upload(view, "notes.txt", "text/plain")
      assert await_upload(view) =~ "Unable to process"
      assert Material.get_media!(media.id).versions == []
    end
  end

  describe "set_media_visibility" do
    for role <- [:owner, :manager] do
      test "#{role} can remove and restore a version", %{conn: conn, project: p, media: media} do
        version = version(media)
        view = open(conn, member(p, unquote(role)), media)

        assert set_visibility(view, version, "removed") =~ "visibility changed successfully"
        assert visibility(version) == :removed

        assert set_visibility(view, version, "visible") =~ "visibility changed successfully"
        assert visibility(version) == :visible
      end
    end

    test "editor cannot remove a version", %{conn: conn, project: project, media: media} do
      version = version(media)
      view = open(conn, member(project, :editor), media)

      assert_unauthorized(fn ->
        set_visibility(view, version, "removed")
      end)

      assert visibility(version) == :visible
    end

    test "editor cannot restore a removed version", %{conn: conn, project: p, media: media} do
      version = version(media, %{visibility: :removed})
      view = open(conn, member(p, :editor), media)

      assert set_visibility(view, version, "visible") =~ "You cannot change"
      assert visibility(version) == :removed
    end

    for role <- [:viewer, :data_only_viewer] do
      test "#{role} cannot change visibility", %{conn: conn, project: project, media: media} do
        version = version(media)
        view = open(conn, member(project, unquote(role)), media)

        for state <- ["removed", "hidden"] do
          assert set_visibility(view, version, state) =~ "You cannot change"
        end

        assert visibility(version) == :visible
      end
    end

    test "non-member cannot remove or restore through their own incident", %{
      conn: conn,
      media: media
    } do
      visible = version(media)
      removed = version(media, %{visibility: :removed})

      own_project = project_fixture()
      own_media = media_fixture(%{project_id: own_project.id})
      user = member(own_project, :owner)

      assert_raise PlatformWeb.Errors.NotFound, fn -> open(conn, user, media) end

      view = open(conn, user, own_media)
      assert set_visibility(view, removed, "visible") =~ "You cannot change"

      assert_unauthorized(fn ->
        set_visibility(view, visible, "removed")
      end)

      assert visibility(visible) == :visible
      assert visibility(removed) == :removed
    end
  end

  describe "rearchive_media_version" do
    setup :with_rearchival_enabled

    for role <- [:owner, :manager, :editor, :viewer] do
      test "#{role} can rearchive a failed version", %{conn: conn, project: p, media: media} do
        version = version(media, %{status: :error})
        view = open(conn, member(p, unquote(role)), media)

        assert rearchive(view, version) =~ "Atlos will rearchive"
        assert status(version) == :complete
      end
    end

    test "owner can rearchive a removed version, but editor cannot", %{
      conn: conn,
      project: project,
      media: media
    } do
      version = version(media, %{status: :error, visibility: :removed})

      view = open(conn, member(project, :editor), media)
      assert rearchive(view, version) =~ "You cannot rearchive"
      assert status(version) == :error

      view = open(conn, member(project, :owner), media)
      assert rearchive(view, version) =~ "Atlos will rearchive"
      assert status(version) == :complete
    end

    test "data-only viewer and non-member cannot rearchive", %{
      conn: conn,
      project: project,
      media: media
    } do
      version = version(media, %{status: :error})

      view = open(conn, member(project, :data_only_viewer), media)
      assert rearchive(view, version) =~ "You cannot rearchive"

      own_project = project_fixture()
      own_media = media_fixture(%{project_id: own_project.id})
      view = open(conn, member(own_project, :owner), own_media)
      assert rearchive(view, version) =~ "You cannot rearchive"

      assert status(version) == :error
    end

    test "cannot rearchive in an archived project", %{conn: conn, project: p, media: media} do
      version = version(media, %{status: :error})
      {:ok, _} = Projects.update_project_active(p, false)

      view = open(conn, member(p, :owner), media)
      assert rearchive(view, version) =~ "You cannot rearchive"
    end
  end
end
