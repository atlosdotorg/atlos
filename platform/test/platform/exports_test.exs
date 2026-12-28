defmodule Platform.ExportsTest do
  # Changes the configuration, e.g., where media is stored
  use Platform.DataCase, async: false
  use Oban.Testing, repo: Platform.Repo

  import ExUnit.CaptureLog
  import Platform.AccountsFixtures
  import Platform.MaterialFixtures
  import Platform.ProjectsFixtures
  import Swoosh.TestAssertions

  alias Platform.Exports
  alias Platform.Exports.Export
  alias Platform.Material
  alias Platform.Notifications.Notification
  alias Platform.Projects
  alias Platform.Workers.ExportWorker

  defmodule FileServer do
    @moduledoc false
    # Serves files according to their names
    import Plug.Conn

    def init(table), do: table

    def call(conn, table) do
      # original-<name>.<extension>
      "original-" <> name = conn.path_info |> List.last() |> Path.rootname()
      count = :ets.update_counter(table, name, 1, {name, 0})

      case {name, count} do
        {"missing" <> _, _} ->
          send_resp(conn, 404, "not here")

        {"forbidden" <> _, _} ->
          send_resp(conn, 403, "no")

        {"broken" <> _, _} ->
          send_resp(conn, 500, "oops")

        {"flaky" <> _, 1} ->
          send_resp(conn, 503, "busy")

        # Stops halfway, and then continues from there
        {"interrupted" <> _, 1} ->
          {:ok, body, conn} = {:ok, contents(name), conn}

          conn =
            conn |> put_resp_header("content-length", "#{byte_size(body)}") |> send_chunked(200)

          {:ok, _} = chunk(conn, binary_part(body, 0, 100_000))
          exit(:shutdown)

        {"interrupted" <> _, _} ->
          ["bytes=" <> range] = get_req_header(conn, "range")
          {offset, "-"} = Integer.parse(range)
          :ets.insert(table, {:offset, offset})
          body = contents(name)
          send_resp(conn, 206, binary_part(body, offset, byte_size(body) - offset))

        _ ->
          send_resp(conn, 200, contents(name))
      end
    end

    def contents("interrupted" <> _), do: :binary.copy("0123456789abcdef", 50_000)
    def contents(name), do: "contents of #{name}"
  end

  setup do
    table = :ets.new(:requests, [:public])

    start_supervised!(
      {Plug.Cowboy, scheme: :http, plug: {FileServer, table}, options: [port: 0, ref: __MODULE__]}
    )

    put_env(:waffle, :asset_host, "http://localhost:#{:ranch.get_port(__MODULE__)}")

    user = user_fixture()
    project = project_fixture(%{code: "EXP"}, owner: user)

    on_exit(fn -> File.rm_rf!(exports_path()) end)

    # Unlike in other tests, don't run jobs immediately
    Process.put(:oban_testing, :manual)

    %{user: user, project: project, requests: table}
  end

  defp put_env(app, key, value) do
    previous = Application.get_env(app, key)
    Application.put_env(app, key, value)
    on_exit(fn -> Application.put_env(app, key, previous) end)
  end

  defp exports_path(), do: Path.join(System.tmp_dir!(), "atlos-exports")

  defp request!(user, type, params) do
    {:ok, export} = Exports.request_export(user, type, params)
    export
  end

  defp run(export) do
    perform_job(ExportWorker, %{export_id: export.id})
  end

  defp prepare!(user, type, params) do
    export = request!(user, type, params)
    assert :ok = run(export)
    reload(export)
  end

  defp reload(export), do: Repo.get!(Export, export.id)

  defp set!(%Export{} = export, attrs),
    do: export |> Ecto.Changeset.change(attrs) |> Repo.update!()

  # Makes it look like nothing happened for a while
  defp make_stale(export) do
    from(e in Export, where: e.id == ^export.id)
    |> Repo.update_all(set: [updated_at: ~U[2024-01-01 00:00:00Z]])
  end

  defp path(export) do
    {:file, path} = Exports.location(export)
    path
  end

  defp rows(export) do
    [path(export) |> File.read!()] |> CSV.decode!(headers: true) |> Enum.to_list()
  end

  # The files' paths within the archive, without the root folder
  defp files(export) do
    {:ok, files} = export |> path() |> String.to_charlist() |> :zip.unzip([:memory])

    Map.new(files, fn {name, contents} ->
      [_root, name] = name |> to_string() |> String.split("/", parts: 2)
      {name, contents}
    end)
  end

  defp notifications(user),
    do: Repo.all(from(n in Notification, where: n.user_id == ^user.id, select: n.content))

  defp jobs(export) do
    from(j in Oban.Job, where: fragment("?->>'export_id' = ?", j.args, ^export.id))
    |> Repo.all()
  end

  defp version_with_files(media, locations) do
    {:ok, version} = Material.create_media_version(media, %{source_url: "https://example.com"})

    {:ok, version} =
      Material.update_media_version(version, %{
        artifacts:
          for {location, type} <- Enum.zip(locations, [:media, :pdf, :upload, :wacz, :viewport]) do
            %{
              id: Ecto.UUID.generate(),
              file_location: location,
              file_hash_sha256: "abc",
              file_size: 10,
              mime_type: "image/png",
              type: type
            }
          end
      })

    version
  end

  defp set_role(user, project, role) do
    Projects.get_project_membership_by_user_and_project(user, project)
    |> Ecto.Changeset.change(role: role)
    |> Repo.update!()
  end

  describe "request_export/3" do
    test "schedules the export, which can be downloaded once it's complete", context do
      %{user: user, project: project} = context
      media = media_fixture(%{project_id: project.id})
      Exports.subscribe(user)

      export = request!(user, :csv, %{"project_id" => project.id, "display" => "map", "x" => "y"})
      assert %{status: :queued, params: params, project_id: project_id} = export
      assert params == %{"project_id" => project.id}
      assert project_id == project.id
      assert [%{queue: "csv_exports"}] = jobs(export)
      refute Exports.can_download?(user, export)

      assert :ok = run(export)
      assert_received {:export_updated, %{status: :running}}
      assert_received {:export_updated, %{status: :complete}}

      export = reload(export)
      assert %{incidents_done: 1, incidents_total: 1, attempts: 1, missing_files: 0} = export
      assert export.file_size == File.stat!(path(export)).size
      assert DateTime.diff(export.expires_at, export.completed_at) == 24 * 3600
      assert Exports.can_download?(user, export)
      assert [%{"slug" => slug}] = rows(export)
      assert slug == media.slug

      assert [notification] = notifications(user)

      assert notification =~
               "Your [export](/exports/#{export.id}) of 1 incident in #{project.name} is ready"

      # They're probably still waiting for it
      assert_no_email_sent()

      # Jobs might run more than once
      assert :ok = run(export)
      assert reload(export) == export
      assert [_] = notifications(user)
    end

    test "returns the export that's in progress, if there is one", context do
      %{user: user, project: project} = context
      params = %{"project_id" => project.id}

      export = request!(user, :full, params)
      assert request!(user, :full, Map.put(params, "query", "ignored")).id == export.id
      assert [%{queue: "full_exports"}] = jobs(export)

      assert request!(user, :csv, params).id != export.id
      other = user_fixture()

      project_membership_fixture(%{project_id: project.id, username: other.username, role: :owner})

      assert request!(other, :full, params).id != export.id

      assert :ok = run(export)
      assert request!(user, :full, params).id != export.id
    end

    test "logs who exports what", %{user: user, project: project} do
      level = Logger.level()
      Logger.configure(level: :notice)
      on_exit(fn -> Logger.configure(level: level) end)

      log = capture_log(fn -> request!(user, :full, %{"project_id" => project.id}) end)
      assert log =~ "[auditor] bulk_export"
      for part <- [project.id, user.username, ~s("type":"full")], do: assert(log =~ part)
    end

    test "requires access to the project", %{project: project} do
      other = user_fixture()

      for type <- [:csv, :full] do
        assert {:error, :unauthorized} =
                 Exports.request_export(other, type, %{"project_id" => project.id})
      end

      for id <- [Ecto.UUID.generate(), "nonsense"], type <- [:csv, :full] do
        assert {:error, :unauthorized} =
                 Exports.request_export(other, type, %{"project_id" => id})
      end

      assert {:error, :unauthorized} = Exports.request_export(other, :full, %{})
    end
  end

  describe "spreadsheets" do
    test "only contain the incidents that match the search, and that the user may see", context do
      %{user: user, project: project} = context
      elsewhere = project_fixture(%{code: "ELSE"}, owner: user)
      viewer = user_fixture()

      for project <- [project, elsewhere] do
        project_membership_fixture(%{
          project_id: project.id,
          username: viewer.username,
          role: :viewer
        })
      end

      visible = media_fixture(%{project_id: project.id})
      also_visible = media_fixture(%{project_id: elsewhere.id})
      hidden = media_fixture(%{project_id: project.id})
      hidden |> Ecto.Changeset.change(attr_restrictions: ["Hidden"]) |> Repo.update!()
      _not_a_member = media_fixture()

      slugs = fn user, params ->
        user |> prepare!(:csv, params) |> rows() |> Enum.map(& &1["slug"]) |> Enum.sort()
      end

      assert slugs.(viewer, %{"project_id" => project.id}) == [visible.slug]
      assert slugs.(viewer, %{}) == Enum.sort([visible.slug, also_visible.slug])
      assert slugs.(user, %{"project_id" => project.id}) == Enum.sort([visible.slug, hidden.slug])
    end

    test "respect filters that depend on the user", %{user: user, project: project} do
      [unread, _read] = for _ <- 1..2, do: media_fixture(%{project_id: project.id})

      Repo.insert!(%Notification{user_id: user.id, media_id: unread.id, type: :update})

      assert [%{"slug" => slug}] =
               user |> prepare!(:csv, %{"only_has_unread_notifications" => "true"}) |> rows()

      assert slug == unread.slug
    end
  end

  describe "full exports" do
    test "contain files, and list those that don't exist anymore", context do
      %{user: user, project: project, requests: requests} = context
      media = media_fixture(%{project_id: project.id})

      version =
        version_with_files(media, ["a.png", "missing.mp4", "flaky.jpg", "interrupted.pdf"])

      export = prepare!(user, :full, %{"project_id" => project.id})
      assert %{status: :complete, missing_files: 1, attempts: 1} = export

      name = Material.Media.slug_to_display(Material.get_media!(media.id))
      folder = "#{name}/#{name}-#{version.scoped_id}"
      files = files(export)

      assert files["#{folder}/media_#{name}-#{version.scoped_id}.png"] == "contents of a.png"

      assert files["#{folder}/upload_#{name}-#{version.scoped_id}.jpg"] ==
               "contents of flaky.jpg"

      # Continues where it was interrupted, rather than starting again
      assert files["#{folder}/wacz_#{name}-#{version.scoped_id}.pdf"] ==
               FileServer.contents("interrupted.pdf")

      assert [offset: offset] = :ets.lookup(requests, :offset)
      assert offset > 0

      assert files["MISSING.txt"] =~ "#{folder}/pdf_#{name}-#{version.scoped_id}.mp4\n"
      refute files["MISSING.txt"] =~ "media_"
      refute Map.has_key?(files, "#{folder}/pdf_#{name}-#{version.scoped_id}.mp4")

      # We don't try again if there's no use
      assert [{_, 1}] = :ets.lookup(requests, "missing.mp4")
    end

    test "don't run out of connections if many files are missing", context do
      %{user: user, project: project} = context

      for i <- 1..15 do
        media_fixture(%{project_id: project.id})
        |> version_with_files(for j <- 1..5, do: "missing-#{i}-#{j}.png")
      end

      export = prepare!(user, :full, %{"project_id" => project.id})
      assert %{status: :complete, missing_files: 75} = export
      assert :hackney_pool.get_stats(:downloads)[:in_use_count] == 0
    end

    test "fail if we can't access any files", %{user: user, project: project} do
      media = media_fixture(%{project_id: project.id})
      version_with_files(media, ["forbidden.png"])
      export = request!(user, :full, %{"project_id" => project.id})
      assert capture_log(fn -> assert {:snooze, 30} = run(export) end) =~ "Could not access any"

      # S3 also responds with this for files that don't exist
      version_with_files(media, ["a.png"])
      assert :ok = run(export)
      assert %{status: :complete, missing_files: 1} = reload(export)
    end

    test "don't fail because of files on other sites that are gone", context do
      %{user: user, project: project} = context
      media = media_fixture(%{project_id: project.id})
      # Nothing listens on this port
      version_with_files(media, ["https://localhost:1/image.png", "here.png"])

      export = prepare!(user, :full, %{"project_id" => project.id})
      assert %{status: :complete, missing_files: 1} = export
      assert files(export)["MISSING.txt"] =~ ".png"
    end

    test "are tried again if a file can't be downloaded for now", context do
      %{user: user, project: project} = context
      media_fixture(%{project_id: project.id}) |> version_with_files(["a.png", "broken.png"])
      export = request!(user, :full, %{"project_id" => project.id})

      assert capture_log(fn -> assert {:snooze, 30} = run(export) end) =~ "500"
      assert %{status: :queued, attempts: 1} = reload(export)
      refute File.exists?(path(reload(export)))
      assert notifications(user) == []
    end

    test "work for empty projects", %{user: user, project: project} do
      export = prepare!(user, :full, %{"project_id" => project.id})
      assert %{incidents_done: 0, incidents_total: 0} = export
      assert export |> files() |> Map.keys() |> Enum.sort() == ["README.txt", "project.json"]
    end

    test "require being a manager, and the feature, at every step", context do
      %{user: user, project: project} = context
      params = %{"project_id" => project.id}

      for role <- [:editor, :viewer, :data_only_viewer] do
        other = user_fixture()

        project_membership_fixture(%{project_id: project.id, username: other.username, role: role})

        assert {:error, :unauthorized} = Exports.request_export(other, :full, params)
      end

      complete = prepare!(user, :full, params)
      waiting = request!(user, :full, params)

      features = Application.get_env(:platform, :features)
      put_env(:platform, :features, Keyword.put(features, :full_export, false))
      assert {:error, :unauthorized} = Exports.request_export(user, :full, params)
      refute Exports.can_download?(user, complete)
      Application.put_env(:platform, :features, features)
      assert Exports.can_download?(user, complete)

      set_role(user, project, :editor)
      clear_caches()
      refute Exports.can_download?(user, complete)
      assert :ok = run(waiting)
      assert %{status: :failed, file_key: nil, params: params} = reload(waiting)
      assert params == %{}
    end
  end

  # Memberships are remembered for a second
  defp clear_caches() do
    for {{Platform.Projects, :membership, _, _} = key, _} <- Process.get(),
        do: Process.delete(key)

    Memoize.invalidate()
  end

  describe "failures" do
    test "are followed by more attempts, and then a single notification", context do
      %{user: user, project: project} = context
      # Can't be converted to a UUID
      export = request!(user, :csv, %{"project_id" => project.id})
      set!(export, params: %{"project_id" => "nonsense"})

      capture_log(fn ->
        for attempt <- 1..4 do
          assert {:snooze, seconds} = run(export)
          assert seconds == attempt * 30
          assert %{status: :queued, attempts: ^attempt} = reload(export)
          assert notifications(user) == []
        end

        assert :ok = run(export)
      end)

      assert %{status: :failed, attempts: 5, params: params} = reload(export)
      assert params == %{}
      assert [notification] = notifications(user)
      assert notification =~ "We couldn't prepare your export of #{project.name}. Please"

      assert :ok = run(export)
      assert [_] = notifications(user)
    end

    test "can be anything, not just exceptions", %{user: user, project: project} do
      export = request!(user, :csv, %{"project_id" => project.id})
      # Fails when connecting to the storage
      put_env(:waffle, :storage, Waffle.Storage.S3)
      put_env(:waffle, :bucket, fn -> exit(:nope) end)

      assert capture_log(fn -> assert {:snooze, 30} = run(export) end) =~ "failed"
    end

    test "of only one of two processes that prepare the same export are ignored", context do
      %{user: user, project: project} = context
      export = request!(user, :csv, %{"project_id" => project.id})

      # Already being prepared elsewhere
      running = set!(export, status: :running, attempts: 1)
      assert :ok = run(export)
      assert reload(export) == running
    end
  end

  test "shows the project's name as it is in notifications", %{user: user, project: project} do
    {:ok, project} = Projects.update_project(project, %{name: "*Kyiv* [2_0_2](/x)"})
    export = prepare!(user, :full, %{"project_id" => project.id})

    assert [notification] = notifications(user)
    html = notification |> Platform.Utils.render_markdown() |> Floki.parse_fragment!()
    assert Floki.text(html) =~ "Your full project export of *Kyiv* [2_0_2](/x) is ready."
    assert Floki.attribute(html, "a", "href") == ["/exports/#{export.id}"]
  end

  test "doesn't name a project if the export isn't of a single one", %{user: user} do
    export = prepare!(user, :csv, %{})
    assert [notification] = notifications(user)
    assert notification =~ "Your [export](/exports/#{export.id}) of 0 incidents is ready."
  end

  test "mentions the search in notifications", %{user: user, project: project} do
    media_fixture(%{project_id: project.id, attr_description: "near a bridge"})
    prepare!(user, :csv, %{"project_id" => project.id, "query" => " bridge "})
    # Isn't formatted as markdown, and doesn't become too long
    prepare!(user, :csv, %{"query" => "*a* [b](/x) " <> String.duplicate("long ", 40)})

    texts =
      for notification <- notifications(user) do
        notification
        |> Platform.Utils.render_markdown()
        |> Floki.parse_fragment!()
        |> Floki.text()
      end

    assert Enum.any?(
             texts,
             &(&1 =~ "Your export of 1 incident matching “bridge” in #{project.name} is ready.")
           )

    assert long = Enum.find(texts, &(&1 =~ "matching “*a* [b](/x) long"))
    assert long =~ "…” is ready."
    assert String.length(long) < 250
  end

  test "lists the current exports of an entire project", %{user: user, project: project} do
    current = &Exports.current_project_exports(user, &1)
    assert current.(project.id) == %{}

    # Searches aren't included
    prepare!(user, :csv, %{"project_id" => project.id, "query" => "bridge"})
    prepare!(user, :csv, %{})
    assert current.(project.id) == %{}

    earlier = prepare!(user, :csv, %{"project_id" => project.id})
    set!(earlier, inserted_at: DateTime.add(earlier.inserted_at, -60))
    csv = prepare!(user, :csv, %{"project_id" => project.id})
    full = request!(user, :full, %{"project_id" => project.id})
    assert %{csv: %{id: csv_id}, full: %{id: full_id, status: :queued}} = current.(project.id)
    assert {csv_id, full_id} == {csv.id, full.id}

    assert Exports.current_project_exports(user_fixture(), project.id) == %{}

    set!(full, status: :failed)
    set!(csv, expires_at: DateTime.add(csv.expires_at, -48 * 3600))
    assert current.(project.id) == %{}
  end

  test "sends an email if it took a while", %{user: user, project: project} do
    export = request!(user, :full, %{"project_id" => project.id})
    set!(export, inserted_at: DateTime.add(export.inserted_at, -120))
    assert :ok = run(export)

    # It's sent by another process
    assert_receive {:email, email}
    assert email.subject == "Your Atlos export is ready"
    assert [{_, address}] = email.to
    assert address == user.email
    assert email.text_body =~ "Your Atlos full project export is ready. "
    assert email.text_body =~ "http://localhost:4002/exports/#{export.id}\n"
    assert email.text_body =~ "24 hours"
    # It would allow anyone to download the file
    refute email.text_body =~ reload(export).file_key
  end

  test "doesn't mention the project or search in emails", %{user: user, project: project} do
    export = request!(user, :csv, %{"project_id" => project.id, "query" => "bridge"})
    set!(export, inserted_at: DateTime.add(export.inserted_at, -120))
    assert :ok = run(export)

    assert_receive {:email, email}
    assert email.text_body =~ "Your Atlos export is ready. "

    for text <- [email.subject, email.text_body, to_string(email.html_body)] do
      refute text =~ project.name
      refute text =~ "bridge"
    end

    assert [notification] = notifications(user)
    assert notification =~ "matching “bridge”"
  end

  test "shows the progress while preparing", %{user: user, project: project} do
    medias = for _ <- 1..3, do: media_fixture(%{project_id: project.id})
    test = self()

    Exports.Archive.stream(Enum.map(medias, & &1.id), project, user, &send(test, {:progress, &1}))
    |> Stream.run()

    for i <- 0..2, do: assert_received({:progress, %{incidents_done: ^i, missing_files: 0}})
  end

  describe "can_download?/2" do
    test "is false if the user's role changed", %{user: user, project: project} do
      elsewhere = project_fixture(%{code: "ELSE"}, owner: user)
      for project <- [project, elsewhere], do: media_fixture(%{project_id: project.id})
      export = prepare!(user, :csv, %{})
      only_elsewhere = prepare!(user, :csv, %{"project_id" => elsewhere.id})
      assert Exports.can_download?(user, export)
      refute Exports.can_download?(user_fixture(), export)

      # They might not be able to see some of the incidents anymore
      set_role(user, project, :viewer)
      refute Exports.can_download?(user, export)
      assert Exports.can_download?(user, only_elsewhere)
    end

    test "is false if the project was deleted", %{user: user, project: project} do
      export = prepare!(user, :csv, %{"project_id" => project.id})
      Repo.delete_all(from(p in Projects.Project, where: p.id == ^project.id))
      refute Exports.can_download?(user, reload(export))
    end
  end

  describe "clean_up/0" do
    test "deletes files that aren't needed anymore", %{user: user, project: project} do
      params = %{"project_id" => project.id}
      expired = prepare!(user, :csv, params) |> set!(expires_at: ~U[2024-01-01 00:00:00Z])
      current = prepare!(user, :csv, params)
      failed = prepare!(user, :csv, params) |> set!(status: :failed)
      running = prepare!(user, :csv, params) |> set!(status: :running)
      never_started = request!(user, :full, params)

      refute Exports.can_download?(user, expired)
      assert :ok = perform_job(ExportWorker, %{clean_up: true})

      assert %{status: :expired, file_key: nil, params: params} = reload(expired)
      assert params == %{}
      assert %{status: :failed, file_key: nil} = reload(failed)
      for export <- [expired, failed], do: refute(File.exists?(path(export)))

      for export <- [current, running, never_started], do: assert(reload(export) == export)
      for export <- [current, running], do: assert(File.exists?(path(export)))

      # The user is deleted along with their exports
      Repo.delete_all(from(m in Projects.ProjectMembership, where: m.user_id == ^user.id))
      Repo.delete_all(from(n in Notification, where: n.user_id == ^user.id))
      set!(current, user_id: nil)
      Exports.clean_up()
      assert %{status: :expired, file_key: nil} = reload(current)
      refute File.exists?(path(current))
    end

    test "tries again if a file can't be deleted", %{user: user, project: project} do
      [export, other] =
        for _ <- 1..2 do
          prepare!(user, :csv, %{"project_id" => project.id})
          |> set!(expires_at: ~U[2024-01-01 00:00:00Z])
        end

      # A directory with something in it
      path = path(export)
      File.rm!(path)
      File.mkdir_p!(Path.join(path, "x"))

      assert capture_log(fn -> assert :ok = Exports.clean_up() end) =~ export.id
      assert %{status: :complete, file_key: "exports/" <> _} = reload(export)
      # It doesn't affect others
      assert %{status: :expired} = reload(other)

      File.rm_rf!(path)
      Exports.clean_up()
      assert %{status: :expired, file_key: nil} = reload(export)
    end

    test "resumes exports that were interrupted", %{user: user, project: project} do
      export = request!(user, :csv, %{"project_id" => project.id})

      # Waiting for a long time is fine
      make_stale(export)
      Exports.clean_up()
      assert [job] = jobs(export)

      # The server stopped before or while preparing it
      for {status, attempts} <- [queued: 0, running: 1, running: 2] do
        set!(export, status: status, attempts: attempts)
        make_stale(export)
        Repo.update_all(Oban.Job, set: [state: "executing"])
        Exports.clean_up()
        assert [%{id: id, state: "available"}] = jobs(export)
        assert id != job.id
        assert %{status: :queued, attempts: ^attempts} = reload(export)

        # It has only just been scheduled
        Exports.clean_up()
        assert [_] = jobs(export)
      end

      assert :ok = run(export)
      assert %{status: :complete, attempts: 3} = reload(export)
    end

    test "gives up if an export is interrupted repeatedly", %{user: user, project: project} do
      export = request!(user, :csv, %{"project_id" => project.id})
      set!(export, status: :running, attempts: 5)
      make_stale(export)
      for _ <- 1..2, do: Exports.clean_up()
      assert %{status: :failed} = reload(export)
      assert [_] = notifications(user)
    end
  end

  test "stops if another server took over", %{user: user, project: project} do
    media = media_fixture(%{project_id: project.id})
    export = request!(user, :csv, %{"project_id" => project.id})
    [job] = jobs(export)

    # Happens once the export has been started
    :telemetry.attach(
      "take-over",
      [:platform, :repo, :query],
      fn _, _, %{source: source}, _ ->
        if source == "media" and Process.get(:taken_over) == nil do
          Process.put(:taken_over, true)
          set!(reload(export), attempts: 2)
        end
      end,
      nil
    )

    assert :ok = perform_job(ExportWorker, job.args)
    :telemetry.detach("take-over")

    assert %{status: :running, attempts: 2, file_key: nil} = reload(export)
    assert notifications(user) == []
    assert media
  end

  test "deleting the user doesn't lose track of the export", %{project: project} do
    user = user_fixture()
    project_membership_fixture(%{project_id: project.id, username: user.username, role: :editor})
    export = request!(user, :csv, %{"project_id" => project.id}) |> set!(user_id: nil)
    assert :ok = run(export)
    assert %{status: :failed} = reload(export)
  end
end
