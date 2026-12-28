defmodule PlatformWeb.ExportsLiveTest do
  use PlatformWeb.ConnCase, async: true

  import Ecto.Query
  import Phoenix.LiveViewTest
  import Platform.AccountsFixtures
  import Platform.MaterialFixtures
  import Platform.ProjectsFixtures

  alias Platform.Exports.Export
  alias Platform.Repo

  @csv "[phx-click=request_export][phx-value-type=csv]"
  @full "[phx-click=request_export][phx-value-type=full]"

  @dialog "#modal-export-dialog"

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

  # Of everything in the project, as opposed to a search
  defp whole(project, attrs), do: Map.put(attrs, :params, %{"project_id" => project.id})

  defp search(project), do: %{params: %{"project_id" => project.id, "query" => "bridge"}}

  defp complete(), do: %{status: :complete, file_size: 1, expires_at: in_an_hour()}

  defp in_an_hour(), do: DateTime.utc_now() |> DateTime.add(3600) |> DateTime.truncate(:second)

  defp log_in_member(project, role) do
    member = user_fixture()

    project_membership_fixture(%{project_id: project.id, username: member.username, role: role})

    log_in_user(Phoenix.ConnTest.build_conn(), member)
  end

  defp broadcast(user, export, attrs) do
    export = export |> Ecto.Changeset.change(attrs) |> Repo.update!(force: true)
    Phoenix.PubSub.broadcast(Platform.PubSub, "exports:#{user.id}", {:export_updated, export})
  end

  # Events have been received by the time that `render/1` returns
  defp refute_download(), do: refute_received({_ref, {:push_event, "download", _}})

  describe "project page" do
    test "exports a spreadsheet and downloads it once", context do
      %{conn: conn, user: user, project: project} = context
      {:ok, view, _} = live(conn, "/projects/#{project.id}/edit")

      view |> element(@csv) |> render_click()

      assert [%Export{type: :csv, status: :complete} = export] = Repo.all(Export)
      assert export.params == %{"project_id" => project.id}

      path = "/exports/#{export.id}"
      assert_push_event(view, "download", %{url: ^path})

      html = render(view)
      assert html =~ "Your export is ready"
      refute html =~ "You can leave this page"
      assert has_element?(view, "#export-csv a[href='#{path}'][target=_blank]")
      refute has_element?(view, "#export-full a")

      send(view.pid, {:export_updated, export})
      render(view)
      refute_download()

      assert conn |> get(path) |> response(200) =~ "a river"

      # Someone else's exports aren't shown
      {:ok, other_view, _} =
        project |> log_in_member(:manager) |> live("/projects/#{project.id}/edit")

      refute has_element?(other_view, "#export-csv a")

      # They might want a file with newer data
      view |> element("#export-csv button", "Export again") |> render_click()
      assert [_, _] = exports = Repo.all(from(e in Export, where: e.user_id == ^user.id))
      assert %{id: new_id} = Enum.find(exports, &(&1.id != export.id))
      new_path = "/exports/#{new_id}"
      assert_push_event(view, "download", %{url: ^new_path})
    end

    test "exports everything", %{conn: conn, project: project} do
      {:ok, view, _} = live(conn, "/projects/#{project.id}/edit")
      view |> element(@full) |> render_click()

      assert [%Export{type: :full, status: :complete} = export] = Repo.all(Export)
      path = "/exports/#{export.id}"
      assert_push_event(view, "download", %{url: ^path})
      assert has_element?(view, "#export-full a[href='#{path}']", "Download")
      assert has_element?(view, @csv, "Spreadsheet (CSV)")
    end

    test "only lets managers export everything", %{project: project} do
      # Editors can't see the section, but could still send the event
      {:ok, view, _} = project |> log_in_member(:editor) |> live("/projects/#{project.id}")

      assert render_click(view, "request_export", %{"type" => "full"}) =~
               "have permission to export this data"

      assert Repo.all(Export) == []
    end

    test "shows the progress of exports", %{conn: conn, user: user, project: project} do
      export = insert_export(user, project, whole(project, %{type: :full}))
      {:ok, view, _} = live(conn, "/projects/#{project.id}/edit")
      row = fn -> view |> element("#export-full") |> render() end
      assert row.() =~ "Waiting to start"
      refute has_element?(view, @full)
      assert has_element?(view, @csv)
      assert render(view) =~ "You can leave this page"

      update = &broadcast(user, export, &1)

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

      assert row.() =~ ~r/Download\s+4.2 MB/
      assert row.() =~ "3 files could not be retrieved"
      # It wasn't requested from this page
      refute_download()
      refute render(view) =~ "Your export is ready"
      refute render(view) =~ "You can leave this page"
    end

    test "tells the user if an export fails that they came back to", context do
      %{conn: conn, user: user, project: project} = context
      export = insert_export(user, project, whole(project, %{type: :full}))
      other = insert_export(user, project, %{params: %{"query" => "bridge"}})
      {:ok, view, _} = live(conn, "/projects/#{project.id}/edit")

      broadcast(user, other, %{status: :failed, params: %{}})
      refute render(view) =~ "prepare your export"

      broadcast(user, export, %{status: :failed, params: %{}})
      assert render(view) =~ "prepare your export. Please try again."
      assert has_element?(view, @full)
    end

    test "doesn't show exports of searches", context do
      %{conn: conn, user: user, project: project} = context

      insert_export(user, project, %{
        params: %{"project_id" => project.id, "query" => "bridge"}
      })

      {:ok, view, _} = live(conn, "/projects/#{project.id}/edit")
      assert has_element?(view, @csv, "Spreadsheet (CSV)")
      refute render(view) =~ "Waiting to start"
    end

    test "doesn't offer exports that have expired", context do
      %{conn: conn, user: user, project: project} = context
      past = DateTime.add(in_an_hour(), -7200)

      # Until it's cleaned up, it isn't marked as expired yet
      for attrs <- [
            %{status: :expired, expires_at: past},
            %{status: :complete, file_size: 1, expires_at: past}
          ] do
        insert_export(user, project, whole(project, attrs))
        {:ok, view, _} = live(conn, "/projects/#{project.id}/edit")
        assert has_element?(view, @csv, "Spreadsheet (CSV)")
        refute has_element?(view, "#export-csv a")
      end
    end

    test "tells the user if their export fails", context do
      %{conn: conn, user: user, project: project} = context
      # The user is already waiting for this export, so it isn't started again
      export = insert_export(user, project, %{params: %{"project_id" => project.id}})

      {:ok, view, _} = live(conn, "/projects/#{project.id}/edit")
      # Requested in another tab, so this one isn't waiting for it yet
      assert view |> render_click("request_export", %{"type" => "csv"}) =~ "Waiting to start"

      broadcast(user, export, %{status: :running})
      assert render(view) =~ "Preparing"

      broadcast(user, export, %{status: :failed, params: %{}})
      assert render(view) =~ "prepare your export. Please try again."
      assert has_element?(view, @csv)
      refute_download()
    end

    test "doesn't download exports that the page forgot about by reconnecting", context do
      %{conn: conn, user: user, project: project} = context
      export = insert_export(user, project, %{params: %{"project_id" => project.id}})

      {:ok, view, _} = live(conn, "/projects/#{project.id}/edit")
      render_click(view, "request_export", %{"type" => "csv"})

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
      refute has_element?(view, "#export-csv a")
    end

    test "shows the progress in a dialog", %{conn: conn, user: user} = context do
      %{project: project} = context
      url = "/incidents?project_id=#{project.id}&query=bridge"
      export = insert_export(user, project, search(project))
      {:ok, view, _} = live(conn, url)
      refute has_element?(view, @dialog)

      # The user is already waiting for this export
      view |> element("[phx-click=request_export]") |> render_click()
      assert has_element?(view, @dialog, "Waiting to start")
      assert [_] = Repo.all(Export)

      broadcast(user, export, %{status: :running, incidents_done: 1, incidents_total: 4})
      assert view |> element(@dialog) |> render() =~ "width: 25.0%"

      # Other exports don't matter
      other = insert_export(user, project, %{})
      broadcast(user, other, %{status: :running, incidents_done: 3, incidents_total: 4})
      broadcast(user, other, %{status: :failed})
      assert view |> element(@dialog) |> render() =~ "width: 25.0%"

      view |> element("#{@dialog} button[phx-click=close_modal]") |> render_click()
      refute has_element?(view, @dialog)
      broadcast(user, export, %{status: :running, incidents_done: 2, incidents_total: 4})
      refute has_element?(view, @dialog)

      view |> element("[phx-click=request_export]") |> render_click()
      assert view |> element(@dialog) |> render() =~ "width: 50.0%"

      broadcast(user, export, complete())
      assert has_element?(view, @dialog, "Your export is ready")
      assert has_element?(view, "#{@dialog} a[href='/exports/#{export.id}']", "Download")
      assert_push_event(view, "download", %{url: _})
    end

    test "downloads the export if the dialog was closed", context do
      %{conn: conn, user: user, project: project} = context
      export = insert_export(user, project, search(project))
      {:ok, view, _} = live(conn, "/incidents?project_id=#{project.id}&query=bridge")
      view |> element("[phx-click=request_export]") |> render_click()
      # When clicking outside of it, for example
      render_click(view, "close_modal", %{})

      broadcast(user, export, complete())
      assert render(view) =~ "Your export is ready"
      refute has_element?(view, @dialog)
      assert_push_event(view, "download", %{url: _})
    end

    test "lets the user try again if the export fails", context do
      %{conn: conn, user: user, project: project} = context
      export = insert_export(user, project, search(project))
      {:ok, view, _} = live(conn, "/incidents?project_id=#{project.id}&query=bridge")
      view |> element("[phx-click=request_export]") |> render_click()

      broadcast(user, export, %{status: :failed, params: %{}})
      assert has_element?(view, @dialog, "prepare your export")
      refute_download()

      view |> element("#{@dialog} button", "Try again") |> render_click()
      assert has_element?(view, @dialog, "Your export is ready")
      assert [new] = Repo.all(from(e in Export, where: e.id != ^export.id))
      assert %{status: :complete, params: %{"query" => "bridge"}} = new

      # Clicking twice shouldn't cause problems
      render_click(view, "close_modal", %{})
      render_click(view, "retry_export", %{})
      refute has_element?(view, @dialog)
    end

    test "closes the dialog if the user lost access", context do
      %{conn: conn, user: user, project: project} = context
      export = insert_export(user, project, search(project))
      {:ok, view, _} = live(conn, "/incidents?project_id=#{project.id}&query=bridge")
      view |> element("[phx-click=request_export]") |> render_click()

      # They have a different role now
      broadcast(user, export, Map.put(complete(), :project_roles, %{project.id => "viewer"}))
      refute has_element?(view, @dialog)
      assert render(view) =~ "have permission to download this export"
      refute_download()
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
      refute has_element?(view, @dialog)
      refute_download()
    end
  end
end
