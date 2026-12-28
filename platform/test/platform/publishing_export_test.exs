defmodule Platform.PublishingExportTest do
  # What ends up in the ZIP, using real photos and videos
  use PlatformWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Platform.AccountsFixtures
  import Platform.ProjectsFixtures

  alias Platform.Material
  alias Platform.Material.{Media, MediaVersion}
  alias Platform.Projects.Project
  alias Platform.Publishing
  alias Platform.Publishing.{Exporter, FileCleaner}
  alias Platform.Repo
  alias Platform.Uploads.MediaVersionArtifact

  setup %{conn: conn} do
    owner = user_fixture()

    project =
      project_fixture(%{code: "PUB", name: "Public <name>", description: "About it"},
        owner: owner
      )

    dir = Path.join(System.tmp_dir!(), "publishing-test-#{Ecto.UUID.generate()}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    %{conn: log_in_user(conn, owner), owner: owner, project: project, dir: dir}
  end

  defp run!(command, args), do: {_, 0} = System.cmd(command, args, stderr_to_stdout: true)

  # A photo with secrets everywhere that a photo can carry them
  defp photo(dir, name \\ "photo.jpg") do
    path = Path.join(dir, name)
    run!("convert", ["-size", "3000x2000", "gradient:red-blue", "jpeg:" <> path])
    <<0xFF, 0xD8, rest::binary>> = File.read!(path)

    artist = "SECRETartist\0"

    exif =
      "Exif\0\0" <>
        <<"II", 42::little-16, 8::little-32, 1::little-16, 0x013B::little-16, 2::little-16,
          byte_size(artist)::little-32, 26::little-32, 0::little-32>> <> artist

    segment = fn marker, data -> <<0xFF, marker, byte_size(data) + 2::16>> <> data end

    File.write!(
      path,
      <<0xFF, 0xD8>> <> segment.(0xE1, exif) <> segment.(0xFE, "SECRETcomment") <> rest
    )

    path
  end

  defp video(dir) do
    path = Path.join(dir, "video.mp4")

    run!("ffmpeg", [
      "-y",
      "-f",
      "lavfi",
      "-i",
      "testsrc=duration=2:size=320x240:rate=10",
      "-metadata",
      "comment=SECRETvideocomment",
      "-metadata",
      "location=+55.4300+013.8200/",
      path
    ])

    path
  end

  defp incident(project, changes, files) do
    {:ok, media} =
      Material.create_media(%{
        attr_description: "A public description",
        attr_sensitive: ["Not Sensitive"],
        project_id: project.id
      })

    media =
      Repo.get!(Media, media.id)
      |> Ecto.Changeset.change(Map.merge(%{attr_status: "Completed"}, changes))
      |> Repo.update!()

    artifacts =
      for {path, mime_type, type} <- files do
        id = Ecto.UUID.generate()
        {:ok, location} = MediaVersionArtifact.store({path, %{id: id}})
        on_exit(fn -> File.rm_rf!("artifacts/#{id}") end)

        %MediaVersion.MediaVersionArtifact{
          id: id,
          file_location: location,
          file_hash_sha256: "SECREThash",
          file_size: 1,
          mime_type: mime_type,
          type: type
        }
      end

    Repo.insert!(%MediaVersion{
      media_id: media.id,
      scoped_id: 1,
      status: :complete,
      upload_type: :direct,
      source_url: "https://source.example/1",
      artifacts: artifacts
    })

    media
  end

  defp save!(context, attrs) do
    {:ok, project} =
      Publishing.save_settings(
        context.project,
        Map.merge(%{"source_media" => "files"}, attrs),
        context.owner
      )

    project
  end

  defp unzip(binary) do
    {:ok, files} = :zip.unzip(binary, [:memory])
    Map.new(files, fn {name, data} -> {to_string(name), data} end)
  end

  defp download(conn, project), do: post(conn, "/projects/#{project.id}/publish/download")

  defp site_data(files) do
    [data] = for {name, data} <- files, String.ends_with?(name, "site/data.js"), do: data
    "window.SITE=" <> json = data
    json |> String.trim_trailing(";\n") |> Jason.decode!()
  end

  test "the ZIP has the site and nothing private", context do
    %{dir: dir, project: project} = context

    text = Path.join(dir, "SECRETnotes.txt")
    File.write!(text, "SECRETnotes")
    pdf = Path.join(dir, "SECRETreport.pdf")
    File.write!(pdf, "%PDF-1.4 SECRETauthor")
    broken = photo(dir, "SECRETbroken.jpg")
    saved = Path.join(dir, "page.pdf")
    File.write!(saved, "%PDF-1.4 A saved page")

    media =
      incident(project, %{attr_tags: ["SECRETtag"], auto_metadata: %{"k" => "SECRETauto"}}, [
        {saved, "application/pdf", :pdf},
        {photo(dir), "image/jpeg", :upload},
        {broken, "image/jpeg", :upload},
        {video(dir), "video/mp4", :media},
        {text, "text/plain", :upload},
        {pdf, "application/pdf", :upload}
      ])

    # Broken after it was uploaded
    [stored] = Path.wildcard("artifacts/*/original-SECRETbroken*")
    File.write!(stored, "SECRETnotaphoto")

    # Some of the secrets really are in the originals
    assert File.read!(Path.join(dir, "photo.jpg")) =~ "SECRETartist"
    assert File.read!(Path.join(dir, "video.mp4")) =~ "SECRETvideocomment"

    project = save!(context, %{"intro_enabled" => "true", "intro_headline" => "What happened"})
    conn = download(context.conn, project)
    assert [header] = get_resp_header(conn, "content-disposition")
    root = "pub-site-#{Date.utc_today()}"
    assert header == ~s(attachment; filename="#{root}.zip")

    files = conn |> response(200) |> unzip()
    media_dir = "#{root}/site/media/#{media.slug}"

    assert files |> Map.keys() |> Enum.sort() ==
             Enum.sort([
               "#{root}/READ ME FIRST.txt",
               "#{root}/site/index.html",
               "#{root}/site/data.js",
               "#{root}/site/assets/site.js",
               "#{root}/site/assets/site.css",
               "#{media_dir}/1-1.mp4",
               "#{media_dir}/1-1-small.jpg",
               "#{media_dir}/1-2.jpg",
               "#{media_dir}/1-2-small.jpg",
               "#{media_dir}/1-4.pdf"
             ])

    for {name, data} <- files do
      refute data =~ ~r/secret/i, "#{name} has a secret in it"
      refute data =~ "+55.4300", "#{name} says where it was filmed"
      refute data =~ context.owner.username
      refute data =~ context.owner.email
      refute data =~ project.id
      refute data =~ media.id
      refute data =~ "maptiler"
    end

    # Links to the files that made it, and not to the one that didn't
    assert %{"name" => "Public <name>", "intro" => %{"headline" => "What happened"}} =
             data = site_data(files)

    assert [%{"title" => "A public description", "sources" => [%{"files" => shown}]}] =
             data["incidents"]

    assert Enum.map(shown, & &1["path"]) ==
             Enum.map(["1-1.mp4", "1-2.jpg", "1-4.pdf"], &"media/#{media.slug}/#{&1}")

    assert files["#{root}/site/index.html"] =~ "<title>Public &lt;name&gt;</title>"
    refute files["#{root}/site/data.js"] =~ "<"

    read_me = files["#{root}/READ ME FIRST.txt"]
    assert read_me =~ "PUB-#{media.slug}: an uploaded PDF"
    assert read_me =~ "PUB-#{media.slug}: a file of a type"
    assert read_me =~ "PUB-#{media.slug}: a file could not be read"
  end

  test "adding to the site's data is a deliberate act", context do
    # As with the leak tests: check that it's safe for anyone to read first
    incident(context.project, %{attr_sensitive: ["Graphic Violence"]}, [])
    project = save!(context, %{})
    data = context.conn |> download(project) |> response(200) |> unzip() |> site_data()

    assert data |> Map.keys() |> Enum.sort() ==
             ~w(code contact description fields header incidents intro map name published)

    assert data["incidents"] |> hd() |> Map.keys() |> Enum.sort() ==
             ~w(fields graphic ref slug sources title)
  end

  test "cleaned pictures are the right size", %{dir: dir} do
    input = photo(dir)
    [large, small] = Enum.map(["l.jpg", "s.jpg"], &Path.join(dir, &1))
    assert :ok = FileCleaner.clean(:image, input, large)
    assert :ok = FileCleaner.thumbnail(:image, input, small)

    width = fn path -> System.cmd("identify", ["-format", "%w", path]) |> elem(0) end
    assert {width.(large), width.(small)} == {"2400", "640"}
  end

  test "files are judged by what they contain, not by their name", %{dir: dir} do
    output = Path.join(dir, "out.jpg")

    for content <- [
          ~s(<svg xmlns="http://www.w3.org/2000/svg"><image href="/etc/passwd"/></svg>),
          "push graphic-context\nviewbox 0 0 1 1\nimage over 0,0 0,0 '/etc/passwd'",
          "%!PS",
          ""
        ] do
      input = Path.join(dir, "in.jpg")
      File.write!(input, content)
      assert FileCleaner.clean(:image, input, output) == :error
      assert FileCleaner.thumbnail(:image, input, output) == :error
    end

    playlist = Path.join(dir, "in.mp4")
    File.write!(playlist, "#EXTM3U\n#EXTINF:1,\nfile:///etc/passwd\n")
    assert FileCleaner.clean(:video, playlist, Path.join(dir, "out.mp4")) == :error
    assert FileCleaner.clean(:document, playlist, Path.join(dir, "out.pdf")) == :error
  end

  test "exports leave no files behind", context do
    incident(context.project, %{}, [{photo(context.dir), "image/jpeg", :upload}])
    project = save!(context, %{})
    {:ok, site} = Publishing.build(project, project.publishing_settings, context.owner)
    [copy] = site.files

    assert {:ok, written} = Exporter.clean_copy(copy, context.dir)
    assert Enum.map(written, &elem(&1, 0)) == [copy.path, copy.thumbnail]
    refute File.exists?(Path.join(context.dir, "original-#{copy.artifact_id}"))
  end

  describe "preview" do
    test "shows the site, with only the files that would be published", context do
      photo = photo(context.dir)
      media = incident(context.project, %{}, [{photo, "image/jpeg", :upload}])

      unfinished =
        incident(context.project, %{attr_status: "To Do"}, [{photo, "image/jpeg", :upload}])

      project = save!(context, %{})
      base = "/projects/#{project.id}/publish/preview"

      assert context.conn |> get(base) |> redirected_to() == base <> "/"
      assert context.conn |> get(base <> "/") |> html_response(200) =~ "assets/site.js"
      assert context.conn |> get(base <> "/data.js") |> response(200) =~ media.slug
      assert context.conn |> get(base <> "/assets/site.js") |> response(200)

      for name <- ["1-1.jpg", "1-1-small.jpg"] do
        body = context.conn |> get("#{base}/media/#{media.slug}/#{name}") |> response(200)
        assert <<0xFF, 0xD8, _::binary>> = body
        refute body =~ "SECRET"
      end

      for path <- [
            "media/#{unfinished.slug}/1-1.jpg",
            "media/#{media.slug}/1-2.jpg",
            "assets/..%2F..%2Fmix.exs",
            "other"
          ] do
        assert_error_sent(404, fn -> get(context.conn, "#{base}/#{path}") end)
      end
    end

    test "other websites can't read the data by loading it as a script", context do
      incident(context.project, %{}, [])
      project = save!(context, %{})
      path = "/projects/#{project.id}/publish/preview/data.js"
      # Tests skip this protection unless told otherwise
      conn = put_private(context.conn, :plug_skip_csrf_protection, false)

      assert conn |> put_req_header("sec-fetch-site", "same-origin") |> get(path) |> response(200)

      for conn <- [conn, put_req_header(conn, "sec-fetch-site", "cross-site")] do
        assert_error_sent(403, fn -> get(conn, path) end)
      end
    end

    test "works without photos and videos until the owner decides about them", context do
      media = incident(context.project, %{}, [{photo(context.dir), "image/jpeg", :upload}])
      base = "/projects/#{context.project.id}/publish"

      assert context.conn |> get(base <> "/preview/") |> html_response(200)
      data = context.conn |> get(base <> "/preview/data.js") |> response(200)
      assert data =~ media.slug
      refute data =~ ".jpg"

      assert_error_sent(404, fn ->
        get(context.conn, "#{base}/preview/media/#{media.slug}/1-1.jpg")
      end)

      assert context.conn |> post(base <> "/download") |> redirected_to() == base
    end
  end

  test "a download tells the page that asked for it that it has started", context do
    incident(context.project, %{}, [])
    project = save!(context, %{})
    path = "/projects/#{project.id}/publish/download"

    conn = post(context.conn, path, %{"token" => "ab12"})
    assert %{value: "ab12", http_only: false} = conn.resp_cookies["publish_download"]

    for token <- ["a; Domain=x", "", %{"a" => "b"}] do
      refute post(context.conn, path, %{"token" => token}).resp_cookies["publish_download"]
    end
  end

  test "text that names an Atlos user stops the download", context do
    incident(context.project, %{attr_description: "Found by @#{context.owner.username}"}, [])
    project = save!(context, %{})
    assert context.conn |> download(project) |> redirected_to() =~ "/publish"
  end

  test "only owners can publish", context do
    project = save!(context, %{})

    for role <- [:manager, :editor, :viewer] do
      user = user_fixture()

      {:ok, _} =
        Platform.Projects.create_project_membership(%{
          project_id: project.id,
          username: user.username,
          role: role
        })

      conn = build_conn() |> log_in_user(user)
      assert {:error, :unauthorized} = Publishing.save_settings(project, %{}, user)

      assert {:error, :unauthorized} =
               Publishing.check(project, project.publishing_settings, user)

      assert Publishing.list_choices(project, user) == []
      assert_error_sent(404, fn -> download(conn, project) end)

      for path <- ["publish", "publish/preview/", "publish/preview/data.js"] do
        assert_error_sent(404, fn -> get(conn, "/projects/#{project.id}/#{path}") end)
      end

      refute conn |> get("/projects/#{project.id}") |> html_response(200) =~ "/publish"
    end

    assert build_conn() |> download(project) |> redirected_to() == "/users/log_in"
  end

  describe "the owner's page" do
    test "saves each choice and says what stands in the way", context do
      %{conn: conn, project: project} = context
      media = incident(project, %{}, [])

      personal =
        incident(project, %{attr_sensitive: ["Personal Information Visible"]}, [])

      {:ok, view, _} = live(conn, "/projects/#{project.id}/publish")
      assert has_element?(view, "#publish-checks a[href='#publish-media']")
      assert has_element?(view, "#publish-count", "1 incident")
      # It can be looked at before that's decided, but not downloaded
      assert has_element?(view, "#publish-live")
      refute has_element?(view, "#publish-download")
      row = &(view |> element("#publish-#{&1} button[aria-expanded]") |> render_click())

      form = &(view |> form("#publish-form", settings: &1) |> render_change())

      html = form.(%{source_media: "links"})
      assert html =~ "Ready."
      assert has_element?(view, "#publish-download")
      assert %{source_media: :links} = Repo.get!(Project, project.id).publishing_settings

      # Personal information is added one by one, and counted only then
      count = fn ->
        project = Repo.get!(Project, project.id)
        {:ok, check} = Publishing.check(project, project.publishing_settings, context.owner)
        check.status_counts
      end

      assert count.() == %{"Completed" => 1}
      # Said even while the row is closed
      assert has_element?(view, "#publish-incidents", "1 held back")
      refute has_element?(view, "#personal-information")
      row.("incidents")
      view |> element("#personal-information input") |> render_click()
      assert count.() == %{"Completed" => 2}
      assert has_element?(view, "#publish-count", "2 incidents")

      assert Repo.get!(Project, project.id).publishing_settings.personal_information_incident_ids ==
               [personal.id]

      # Unticking everything means nothing, not the defaults
      refute has_element?(view, "#publish-incidents input[value='Cancelled']")
      form.(%{incident_scope: "by_status"})
      form.(%{statuses: [""]})
      assert has_element?(view, "#publish-checks", "No incidents match")
      assert Repo.get!(Project, project.id).publishing_settings.statuses == []

      # Going back to completed incidents forgets the statuses
      form.(%{incident_scope: "completed"})
      refute has_element?(view, "#publish-incidents input[value='Cancelled']")
      assert has_element?(view, "#publish-count", "2 incidents")

      form.(%{incident_scope: "selected"})
      view |> element("#publish-form input[phx-value-id='#{media.id}']") |> render_click()
      assert has_element?(view, "#publish-count", "1 incident")

      # One row is open at a time, and the others say what they are set to
      saved = fn -> Repo.get!(Project, project.id).publishing_settings end
      row.("intro")
      refute has_element?(view, "#publish-incidents input")
      assert saved.().intro_enabled
      form.(%{intro_headline: "The storm"})
      row.("intro")
      assert has_element?(view, "#publish-intro", "The storm")
      assert saved.().intro_enabled
      row.("intro")
      view |> element("#publish-intro button[phx-click='remove']") |> render_click()
      assert %{intro_enabled: false, intro_headline: "The storm"} = saved.()

      row.("corrections")
      form.(%{corrections_contact: "desk@example.org"})
      assert saved.().corrections_contact == "desk@example.org"
      view |> element("#publish-corrections button[phx-click='remove']") |> render_click()
      refute saved.().corrections_contact == "desk@example.org"
      refute has_element?(view, "[name='settings[corrections_contact]']")

      view |> element("#publish-tags button[phx-value-id='date']") |> render_click()
      assert saved.().core_fields == [:geolocation]
      refute has_element?(view, "#publish-tags", "Date")

      # A bad address isn't saved, and stops the download
      row.("map")
      assert form.(%{map_provider: "custom"}) =~ "Add the address of your map style"
      assert has_element?(view, "#publish-checks", "Fix the problem")
      refute has_element?(view, "#publish-download")
      assert Repo.get!(Project, project.id).publishing_settings.map_provider == :openfreemap

      # It stays in sight until it's fixed or given up
      row.("incidents")
      assert has_element?(view, "[name='settings[map_style_url]']")
      row.("map")
      refute has_element?(view, "[name='settings[map_style_url]']")
      assert has_element?(view, "#publish-download")
    end

    test "keeps long lists of fields in the project's groups", context do
      attribute = fn name, attrs ->
        Map.merge(%{id: Ecto.UUID.generate(), name: name, type: :text, enabled: true}, attrs)
      end

      wind = attribute.("Wind", %{})
      note = attribute.("Doubts", %{decorator_for: wind.id})
      others = for n <- 1..20, do: attribute.("Extra #{n}", %{})
      group = %{name: "Weather", member_ids: [wind.id, "time"]}

      project =
        context.project
        |> Ecto.Changeset.change()
        |> Ecto.Changeset.put_embed(
          :attributes,
          Enum.map([wind, note | others], &struct!(Platform.Projects.ProjectAttribute, &1))
        )
        |> Ecto.Changeset.put_embed(:attribute_groups, [
          struct!(Platform.Projects.ProjectAttributeGroup, group)
        ])
        |> Repo.update!()

      media = incident(project, %{attr_date: ~D[2026-10-17]}, [])

      %{media | project_attributes: []}
      |> Ecto.Changeset.change(%{
        project_attributes: [
          %Platform.Material.Media.ProjectAttributeValue{
            id: wind.id,
            project_id: project.id,
            value: "Gusts"
          }
        ]
      })
      |> Repo.update!()

      [%{id: "ungrouped"}, %{id: weather, name: "Weather", fields: fields}] =
        Publishing.list_field_groups(project)

      assert Enum.map(fields, & &1.label) == ["Time", "Wind", "Wind: Doubts"]

      {:ok, view, _} = live(context.conn, "/projects/#{project.id}/publish")
      saved = fn -> Repo.get!(Project, project.id).publishing_settings end
      click = &(view |> element("#publish-details " <> &1) |> render_click())
      group = "#publish-group-#{weather}"

      view |> element("#publish-details button[aria-expanded]") |> render_click()

      # Closed to begin with, and shows only what's filled in
      refute has_element?(view, "#{group} input")
      click.("#{group} button")
      assert has_element?(view, "#{group} label", "Gusts")
      refute has_element?(view, "#{group} label", "Doubts")

      click.("input[phx-value-id='#{wind.id}']")
      assert saved.().custom_field_ids == [wind.id]
      click.("#{group} button[phx-click='toggle_empty']")
      assert has_element?(view, "#{group} label", "Doubts")

      # What's chosen out of sight stays chosen
      click.("#{group} button[phx-click='toggle_group']")
      refute has_element?(view, "#{group} input")
      assert has_element?(view, group, "1 of 3")

      search = fn text ->
        view
        |> form("#publish-form", settings: %{_field_search: text})
        |> render_change(%{"_target" => ["settings", "_field_search"]})
      end

      search.("extra 20")
      assert has_element?(view, "#publish-details label", "Extra 20")
      refute has_element?(view, "#publish-details label", "Extra 2 ")
      refute has_element?(view, group)
      click.("input[phx-value-id='#{List.last(others).id}']")
      assert search.("nothing like it") =~ "No attributes match"
      view |> form("#publish-form", settings: %{source_media: "links"}) |> render_change()

      assert Enum.sort(saved.().custom_field_ids) ==
               Enum.sort([wind.id, List.last(others).id])

      assert saved.().core_fields == [:date, :geolocation]
    end

    test "says who is named and where", context do
      media =
        incident(context.project, %{attr_description: "By @#{context.owner.username}"}, [])

      save!(context, %{})
      {:ok, view, _} = live(context.conn, "/projects/#{context.project.id}/publish")
      assert has_element?(view, "#publish-checks", "PUB-#{media.slug}")
      assert has_element?(view, "#publish-checks", context.owner.username)
      refute has_element?(view, "#publish-live")
    end
  end

  describe "the logo or header image" do
    test "is cleaned, previewed, exported and removed", %{dir: dir} = context do
      logo = Path.join(dir, "secret-name.png")

      run!(
        "convert",
        ["-size", "300x100", "xc:none", "-fill", "red"] ++
          ["-draw", "circle 50,50 50,10", "-set", "comment", "made by someone", logo]
      )

      save!(context, %{})
      incident(context.project, %{}, [])
      page = "/projects/#{context.project.id}/publish"
      {:ok, view, _} = live(context.conn, page)
      view |> element("#publish-header button[aria-expanded]") |> render_click()

      view
      |> file_input("#publish-form", :header, [
        %{name: "secret-name.png", content: File.read!(logo), type: "image/png"}
      ])
      |> render_upload("secret-name.png")

      project = Platform.Projects.get_project!(context.project.id)
      %{header_image: name} = Publishing.get_settings(project)
      stored = "site_images/#{project.id}/#{name}"
      on_exit(fn -> File.rm_rf!("site_images/#{project.id}") end)
      assert has_element?(view, "#publish-header img[src$='preview/header/#{name}']")
      assert File.exists?(stored)

      view
      |> element("#publish-form")
      |> render_change(%{"settings" => %{"header_style" => "banner"}})

      files = context.conn |> download(project) |> response(200) |> unzip()
      {path, image} = Enum.find(files, fn {path, _} -> path =~ "/header/" end)
      assert path =~ ~r"/site/header/[0-9a-f-]{36}\.png$"
      assert image =~ "PNG"
      refute image =~ "someone"
      assert site_data(files)["header"] == %{"path" => "header/#{name}", "style" => "banner"}
      refute inspect(Map.keys(files)) =~ "secret-name"

      out = Path.join(dir, "out.png")
      File.write!(out, image)
      # Still see-through
      assert {"0", 0} = System.cmd("convert", [out, "-format", "%[fx:p{290,90}.a]", "info:"])

      assert context.conn |> get("#{page}/preview/header/#{name}") |> response(200) == image
      assert_error_sent 404, fn -> get(context.conn, "#{page}/preview/header/other.png") end

      view |> element("#publish-header button[phx-click='remove']") |> render_click()
      refute has_element?(view, "#publish-header img")
      refute File.exists?(stored)
    end

    test "can't be set from the form, or by anything that isn't an image",
         %{dir: dir} = context do
      {:ok, project} =
        Publishing.save_settings(context.project, %{"header_image" => "../x.png"}, context.owner)

      assert Publishing.get_settings(project).header_image == nil

      svg = Path.join(dir, "logo.png")
      File.write!(svg, "<svg xmlns='http://www.w3.org/2000/svg'><script>alert(1)</script></svg>")

      assert {:error, :unreadable} =
               Publishing.save_header_image(project, svg, context.owner)

      assert {:error, :unauthorized} =
               Publishing.save_header_image(
                 project,
                 svg,
                 Platform.AccountsFixtures.user_fixture()
               )
    end
  end

  test "settings are checked", context do
    bad = [
      %{"corrections_contact" => "javascript:alert(1)"},
      %{"corrections_contact" => "a@b.org?bcc=x@y.org"},
      %{"corrections_contact" => "http://example.org"},
      %{"map_provider" => "custom"},
      %{"map_provider" => "custom", "map_style_url" => "http://tiles.example/style.json"},
      %{"map_provider" => "other"},
      %{"core_fields" => ["status"]}
    ]

    for attrs <- bad do
      assert {:error, %Ecto.Changeset{}} =
               Publishing.save_settings(context.project, attrs, context.owner)
    end

    for contact <- ["", "a@b.org", "https://example.org/contact"] do
      assert {:ok, _} =
               Publishing.save_settings(
                 context.project,
                 %{"corrections_contact" => contact},
                 context.owner
               )
    end
  end
end
