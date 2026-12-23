defmodule PlatformWeb.ExportsLiveTest do
  use PlatformWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Platform.AccountsFixtures
  import Platform.MaterialFixtures
  import Platform.ProjectsFixtures

  alias Platform.Exports.Export
  alias Platform.Repo

  @csv "[phx-click=request_export][phx-value-type=csv]"
  @full "[phx-click=request_export][phx-value-type=full]"

  setup :register_and_log_in_user

  setup %{user: user} do
    project = project_fixture(%{name: "Exported", code: "EXP"}, owner: user)

    for description <- ["near a river", "near a bridge"] do
      media_fixture(%{project_id: project.id, attr_description: description})
    end

    %{project: project}
  end

  defp insert_export(user, project, attrs) do
    Repo.insert!(
      struct!(
        %Export{type: :csv, user_id: user.id, project_id: project.id, status: :queued},
        attrs
      )
    )
  end

  defp in_an_hour(), do: DateTime.utc_now() |> DateTime.add(3600) |> DateTime.truncate(:second)

  defp log_in_member(project, role) do
    member = user_fixture()

    project_membership_fixture(%{project_id: project.id, username: member.username, role: role})

    log_in_user(Phoenix.ConnTest.build_conn(), member)
  end

  # Events have been received by the time that `render/1` returns
  defp refute_download(), do: refute_received({_ref, {:push_event, "download", _}})

  describe "project page" do
    test "exports a spreadsheet and downloads it once", context do
      %{conn: conn, user: user, project: project} = context
      {:ok, view, html} = live(conn, "/projects/#{project.id}/edit")
      refute html =~ "Recent Exports"

      view |> element(@csv) |> render_click()

      assert [%Export{type: :csv, status: :complete} = export] = Repo.all(Export)
      assert export.params == %{"project_id" => project.id}

      path = "/exports/#{export.id}"
      assert_push_event(view, "download", %{url: ^path})

      html = render(view)
      assert html =~ "Your export is ready"
      refute html =~ "preparing your export"
      assert has_element?(view, "#export-#{export.id} a[href='#{path}'][target=_blank]")

      send(view.pid, {:export_updated, export})
      render(view)
      refute_download()

      assert conn |> get(path) |> response(200) =~ "a river"

      # Someone else's exports aren't shown
      refute log_in_member(project, :manager)
             |> live("/projects/#{project.id}/edit")
             |> elem(2) =~ "Recent Exports"

      assert Platform.Exports.list_recent_exports(user, project.id) |> length() == 1
    end

    test "exports everything", %{conn: conn, project: project} do
      {:ok, view, _} = live(conn, "/projects/#{project.id}/edit")
      view |> element(@full) |> render_click()

      assert [%Export{type: :full, status: :complete} = export] = Repo.all(Export)
      path = "/exports/#{export.id}"
      assert_push_event(view, "download", %{url: ^path})
      assert view |> element("#export-#{export.id}") |> render() =~ "All data and media (ZIP)"
    end

    test "only lets managers export everything", %{project: project} do
      # Editors can't see the section, but could still send the event
      {:ok, view, _} = project |> log_in_member(:editor) |> live("/projects/#{project.id}")

      assert render_click(view, "request_export", %{"type" => "full"}) =~
               "have permission to export this data"

      assert Repo.all(Export) == []
    end

    test "shows the progress of exports", %{conn: conn, user: user, project: project} do
      export = insert_export(user, project, %{status: :queued})
      {:ok, view, _} = live(conn, "/projects/#{project.id}/edit")
      row = fn -> view |> element("#export-#{export.id}") |> render() end
      assert row.() =~ "Waiting to start"

      update = fn attrs ->
        export = export |> Ecto.Changeset.change(attrs) |> Repo.update!(force: true)
        Phoenix.PubSub.broadcast(Platform.PubSub, "exports:#{user.id}", {:export_updated, export})
      end

      update.(%{status: :running})
      assert row.() =~ "Preparing"

      update.(%{status: :running, incidents_done: 1200, incidents_total: 10_000})
      assert row.() =~ ~r/1,200 of\s+10,000\s+incidents/
      assert row.() =~ "width: 12.0%"

      # There might be nothing to export
      update.(%{status: :running, incidents_done: 0, incidents_total: 0})
      assert row.() =~ "width: 100%"

      update.(%{
        status: :complete,
        file_size: 4_210_000,
        missing_files: 3,
        expires_at: in_an_hour()
      })

      assert row.() =~ "Download"
      assert row.() =~ "4.2 MB"
      assert row.() =~ "3 files could not be retrieved"
      # It wasn't requested from this page
      refute_download()
      refute render(view) =~ "Your export is ready"

      update.(%{status: :failed})
      assert row.() =~ "Failed"
      refute row.() =~ "Download"
    end

    test "doesn't offer exports that have expired", context do
      %{conn: conn, user: user, project: project} = context
      past = DateTime.add(in_an_hour(), -7200)

      # Until it's cleaned up, it isn't marked as expired yet
      for attrs <- [
            %{status: :expired, expires_at: past},
            %{status: :complete, file_size: 1, expires_at: past}
          ] do
        export = insert_export(user, project, attrs)
        {:ok, view, _} = live(conn, "/projects/#{project.id}/edit")
        row = view |> element("#export-#{export.id}") |> render()
        assert row =~ "Expired"
        refute row =~ "Download"
      end
    end

    test "tells the user if their export fails", context do
      %{conn: conn, user: user, project: project} = context
      # The user is already waiting for this export, so it isn't started again
      export = insert_export(user, project, %{params: %{"project_id" => project.id}})

      {:ok, view, _} = live(conn, "/projects/#{project.id}/edit")
      assert view |> element(@csv) |> render_click() =~ "preparing your export"

      send(view.pid, {:export_updated, %{export | status: :running}})
      assert render(view) =~ "preparing your export"

      send(view.pid, {:export_updated, %{export | status: :failed}})
      html = render(view)
      assert html =~ "prepare your export. Please try again."
      refute html =~ "preparing your export"
      refute_download()
    end

    test "doesn't download exports that the page forgot about by reconnecting", context do
      %{conn: conn, user: user, project: project} = context
      export = insert_export(user, project, %{params: %{"project_id" => project.id}})

      {:ok, view, _} = live(conn, "/projects/#{project.id}/edit")
      view |> element(@csv) |> render_click()

      {:ok, view, _} = live(conn, "/projects/#{project.id}/edit")

      complete = %{export | status: :complete, file_size: 1, expires_at: in_an_hour()}
      send(view.pid, {:export_updated, complete})
      render(view)
      refute_download()
    end
  end

  describe "incidents page" do
    test "exports the search results that are currently shown", context do
      %{conn: conn, project: project} = context
      {:ok, view, _} = live(conn, "/incidents?display=table&project_id=#{project.id}")

      # The page is patched when the search changes
      view
      |> form("#search-form", search: %{query: "bridge"})
      |> render_submit()

      view |> element("[phx-click=request_export]") |> render_click()

      assert [%Export{type: :csv, status: :complete} = export] = Repo.all(Export)
      assert export.params["query"] == "bridge"

      path = "/exports/#{export.id}"
      assert_push_event(view, "download", %{url: ^path})

      csv = conn |> get(path) |> response(200)
      assert csv =~ "a bridge"
      refute csv =~ "a river"

      {:ok, view, _} = live(conn, "/projects/#{project.id}/edit")
      assert view |> element("#export-#{export.id}") |> render() =~ "Search results (CSV)"
    end

    test "exports from every kind of view", %{conn: conn} do
      for display <- ["cards", "table", "map"] do
        {:ok, view, _} = live(conn, "/incidents?display=#{display}")
        view |> element("[phx-click=request_export]") |> render_click()
        assert_push_event(view, "download", %{url: "/exports/" <> _})
      end
    end

    test "doesn't export projects that the user can't access", %{conn: conn} do
      project = project_fixture()
      {:ok, view, _} = live(conn, "/incidents?project_id=#{project.id}")
      view |> element("[phx-click=request_export]") |> render_click()
      assert render(view) =~ "have permission to export this data"
      refute_download()
    end
  end
end
