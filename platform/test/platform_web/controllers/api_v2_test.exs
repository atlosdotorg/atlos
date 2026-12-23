defmodule PlatformWeb.APIV2Test do
  alias Platform.Updates
  use PlatformWeb.ConnCase
  import Platform.APIFixtures
  import Platform.MaterialFixtures
  import Platform.ProjectsFixtures
  alias Platform.Material

  test "GET /api/v2/incidents", %{conn: conn} do
    noauth_conn = get(conn, "/api/v2/incidents")
    assert json_response(noauth_conn, 401) == %{"error" => "invalid token or token not found"}

    noauth_conn = get(put_req_header(conn, "authorization", "Bearer "), "/api/v2/incidents")
    assert json_response(noauth_conn, 401) == %{"error" => "invalid token or token not found"}

    noauth_conn = get(put_req_header(conn, "authorization", "Bearer bad"), "/api/v2/incidents")
    assert json_response(noauth_conn, 401) == %{"error" => "invalid token or token not found"}

    project = project_fixture()
    legacy_token = api_token_fixture_legacy()
    token = api_token_fixture(%{project_id: project.id})

    # Ensure legacy tokens can't connect to v2
    noauth_conn =
      get(
        put_req_header(conn, "authorization", "Bearer " <> legacy_token.value),
        "/api/v2/incidents"
      )

    assert json_response(noauth_conn, 401) == %{"error" => "invalid token or token not found"}

    # Ensure new tokens can't connect to v1
    noauth_conn =
      get(put_req_header(conn, "authorization", "Bearer " <> token.value), "/api/v1/media")

    assert json_response(noauth_conn, 401) == %{"error" => "invalid token or token not found"}

    auth_conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token.value)
      |> get("/api/v2/incidents")

    assert json_response(auth_conn, 200) == %{"results" => [], "previous" => nil, "next" => nil}

    media = media_fixture(%{project_id: project.id})

    # Create a second incident that should *not* show up in the results
    other_project = project_fixture()
    media_fixture(%{project_id: other_project.id})

    auth_conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token.value)
      |> get("/api/v2/incidents")

    assert json_response(auth_conn, 200) == %{
             # Manually fetch since the database will change certain values
             "results" => [
               Jason.decode!(Jason.encode!(Material.get_media!(media.id)))
             ],
             "previous" => nil,
             "next" => nil
           }
  end

  test "GET /api/v2/incidents with pagination" do
    n = 1501
    project = project_fixture()

    other_project = project_fixture()

    Enum.map(0..(n - 1), fn _ -> media_fixture(%{project_id: project.id}) end)
    Enum.map(0..(n - 1), fn _ -> media_fixture(%{project_id: other_project.id}) end)

    token = api_token_fixture(%{project_id: project.id})

    {media, final_next} =
      Enum.reduce(0..(ceil(n / 50) + 25), {[], :start}, fn _, {elems, next} ->
        if is_nil(next) do
          {elems, nil}
        else
          auth_conn =
            build_conn()
            |> put_req_header("authorization", "Bearer " <> token.value)
            |> get(
              if next != :start,
                do: "/api/v2/incidents?cursor=#{next}",
                else: "/api/v2/incidents"
            )

          %{"results" => results, "previous" => _prev, "next" => new_next} =
            json_response(auth_conn, 200)

          {elems ++ results, new_next}
        end
      end)

    media = media |> Enum.sort() |> Enum.dedup()

    assert length(media) == n
    assert final_next == nil
  end

  test "GET /api/v2/updates with pagination" do
    n = 101
    project = project_fixture()

    other_project = project_fixture()

    Enum.map(0..(n - 1), fn _ ->
      m = media_fixture(%{project_id: project.id})
      {:ok, _} = Updates.post_bot_comment(m, "foo")
    end)

    Enum.map(0..(n - 1), fn _ ->
      m = media_fixture(%{project_id: other_project.id})
      {:ok, _} = Updates.post_bot_comment(m, "foo")
    end)

    token = api_token_fixture(%{project_id: project.id})

    {updates, final_next} =
      Enum.reduce(0..(ceil(n / 50) + 25), {[], :start}, fn _, {elems, next} ->
        if is_nil(next) do
          {elems, nil}
        else
          auth_conn =
            build_conn()
            |> put_req_header("authorization", "Bearer " <> token.value)
            |> get(
              if next != :start,
                do: "/api/v2/updates?cursor=#{next}",
                else: "/api/v2/updates"
            )

          %{"results" => results, "previous" => _prev, "next" => new_next} =
            json_response(auth_conn, 200)

          {elems ++ results, new_next}
        end
      end)

    updates = updates |> Enum.sort() |> Enum.dedup()

    assert length(updates) == n
    assert final_next == nil
  end

  test "GET /api/v2/source_material", %{conn: conn} do
    noauth_conn = get(conn, "/api/v2/source_material")
    assert json_response(noauth_conn, 401) == %{"error" => "invalid token or token not found"}

    project = project_fixture()
    token = api_token_fixture(%{project_id: project.id})

    auth_conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token.value)
      |> get("/api/v2/source_material")

    assert json_response(auth_conn, 200) == %{"results" => [], "previous" => nil, "next" => nil}

    media = media_fixture(%{project_id: project.id})
    media_version_fixture(%{media_id: media.id})

    # Create a media version that should *not* show up in the results
    other_project = project_fixture()
    other_media = media_fixture(%{project_id: other_project.id})
    media_version_fixture(%{media_id: other_media.id})

    auth_conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token.value)
      |> get("/api/v2/source_material")

    assert json_response(auth_conn, 200) == %{
             "results" =>
               Jason.decode!(
                 Jason.encode!(
                   Material.list_media_versions()
                   |> Enum.filter(&(&1.media.project_id == project.id))
                 )
               ),
             "previous" => nil,
             "next" => nil
           }
  end

  test "POST /api/v2/add_comment/:slug" do
    project = project_fixture()
    other_project = project_fixture()

    underpermissioned_token = api_token_fixture(%{project_id: project.id})
    token = api_token_fixture(%{project_id: project.id, permissions: [:read, :comment]})

    other_token =
      api_token_fixture(%{project_id: other_project.id, permissions: [:read, :comment]})

    media = media_fixture(%{project_id: project.id})
    media_fixture(%{project_id: other_project.id})

    noauth_conn = post(build_conn(), "/api/v2/add_comment/#{media.slug}", %{})
    assert json_response(noauth_conn, 401) == %{"error" => "invalid token or token not found"}

    # This one should work
    auth_conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token.value)
      |> post("/api/v2/add_comment/#{media.slug}", %{"message" => "test"})

    assert json_response(auth_conn, 200) == %{"success" => true}
    assert length(Platform.Updates.list_updates()) == 1

    # This one should fail because the token doesn't have the right permissions
    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> underpermissioned_token.value)
      |> post("/api/v2/add_comment/#{media.slug}", %{"message" => "test"})

    assert json_response(conn, 401) == %{"error" => "api token not authorized to post comment"}

    # This one should fail because the media doesn't exist
    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token.value)
      |> post("/api/v2/add_comment/ABCDEFG", %{"message" => "test"})

    assert json_response(conn, 401) == %{"error" => "incident not found"}

    # This one should fail because the media is in the wrong project
    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> other_token.value)
      |> post("/api/v2/add_comment/#{media.slug}", %{"message" => "test"})

    assert json_response(conn, 401) == %{"error" => "incident not found"}
  end

  test "POST /api/v2/update/:slug/geolocation sets the location" do
    project = project_fixture()
    token = api_token_fixture(%{project_id: project.id, permissions: [:read, :comment, :edit]})
    media = media_fixture(%{project_id: project.id})

    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token.value)
      |> post("/api/v2/update/#{media.slug}/geolocation", %{
        "message" => "Located",
        "value" => "49.84,24.03"
      })

    assert json_response(conn, 200) == %{"success" => true}
    assert Material.get_media!(media.id).attr_geolocation.coordinates == {24.03, 49.84}
  end

  test "POST /api/v2/update/:slug/:attribute" do
    project = project_fixture()
    other_project = project_fixture()

    underpermissioned_token =
      api_token_fixture(%{project_id: project.id, permissions: [:read, :comment]})

    token = api_token_fixture(%{project_id: project.id, permissions: [:read, :comment, :edit]})

    other_token =
      api_token_fixture(%{project_id: other_project.id, permissions: [:read, :comment, :edit]})

    media = media_fixture(%{project_id: project.id})
    media_fixture(%{project_id: other_project.id})

    noauth_conn = post(build_conn(), "/api/v2/update/#{media.slug}/description", %{})
    assert json_response(noauth_conn, 401) == %{"error" => "invalid token or token not found"}

    # This one should work
    auth_conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token.value)
      |> post("/api/v2/update/#{media.slug}/description", %{
        "message" => "test",
        "value" => "new description"
      })

    assert json_response(auth_conn, 200) == %{"success" => true}
    assert length(Platform.Updates.list_updates()) == 1
    assert Material.get_media!(media.id).attr_description == "new description"

    # As should this one (project attribute)
    project_attribute = project.attributes |> Enum.find(&(&1.name == "Impact"))

    auth_conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token.value)
      |> post("/api/v2/update/#{media.slug}/#{project_attribute.id}", %{
        "message" => "test",
        "value" => project_attribute.options
      })

    assert json_response(auth_conn, 200) == %{"success" => true}
    assert length(Platform.Updates.list_updates()) == 2

    assert (Material.get_media!(media.id).project_attributes
            |> Enum.find(&(&1.id == project_attribute.id))).value == project_attribute.options

    # This one should fail because the token doesn't have the right permissions
    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> underpermissioned_token.value)
      |> post("/api/v2/update/#{media.slug}/description", %{
        "message" => "test",
        "value" => "new description"
      })

    assert json_response(conn, 401) == %{"error" => "api token not authorized to edit"}

    # This one should fail because the media doesn't exist
    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token.value)
      |> post("/api/v2/update/ABCDEFG/description", %{
        "message" => "test",
        "value" => "new description"
      })

    assert json_response(conn, 401) == %{"error" => "incident not found"}

    # This one should fail because the media is in the wrong project
    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> other_token.value)
      |> post("/api/v2/update/#{media.slug}/description", %{
        "message" => "test",
        "value" => "new description"
      })

    assert json_response(conn, 401) == %{"error" => "incident not found"}
  end

  test "POST /api/v2/source_material/new/:slug" do
    project = project_fixture()
    other_project = project_fixture()

    underpermissioned_token =
      api_token_fixture(%{project_id: project.id, permissions: [:read, :comment]})

    token = api_token_fixture(%{project_id: project.id, permissions: [:read, :comment, :edit]})

    other_token =
      api_token_fixture(%{project_id: other_project.id, permissions: [:read, :comment, :edit]})

    media = media_fixture(%{project_id: project.id})
    media_fixture(%{project_id: other_project.id})

    noauth_conn = post(build_conn(), "/api/v2/source_material/new/#{media.slug}", %{})
    assert json_response(noauth_conn, 401) == %{"error" => "invalid token or token not found"}

    # This one should work
    auth_conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token.value)
      |> post("/api/v2/source_material/new/#{media.slug}", %{
        "url" => "https://atlos.org"
      })

    %{"success" => true, "result" => version} = json_response(auth_conn, 200)
    assert version["source_url"] == "https://atlos.org"
    assert version["upload_type"] == "user_provided"

    # Now verify the version was created
    new_material = Material.get_media!(media.id)
    version = new_material.versions |> Enum.find(&(&1.id == version["id"]))
    assert not is_nil(version)
    assert version.scoped_id == 1

    # Do it again, this time with archival
    auth_conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token.value)
      |> post("/api/v2/source_material/new/#{media.slug}", %{
        "url" => "https://atlos.org",
        "archive" => "true"
      })

    %{"success" => true, "result" => version} = json_response(auth_conn, 200)
    assert version["source_url"] == "https://atlos.org"
    assert version["upload_type"] == "direct"
    assert version["scoped_id"] == 2
    # This one should fail because the token doesn't have the right permissions
    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> underpermissioned_token.value)
      |> post("/api/v2/source_material/new/#{media.slug}", %{
        "url" => "https://atlos.org",
        "archive" => "true"
      })

    assert json_response(conn, 401) == %{"error" => "incident not found or unauthorized"}

    # This one should fail because the media doesn't exist
    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token.value)
      |> post("/api/v2/source_material/new/abcde", %{
        "url" => "https://atlos.org",
        "archive" => "true"
      })

    assert json_response(conn, 401) == %{"error" => "incident not found or unauthorized"}

    # This one should fail because the media is in the wrong project
    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> other_token.value)
      |> post("/api/v2/source_material/new/#{media.slug}", %{
        "url" => "https://atlos.org",
        "archive" => "true"
      })

    assert json_response(conn, 401) == %{"error" => "incident not found or unauthorized"}
  end

  test "POST /source_material/metadata/:version_id/:namespace" do
    project = project_fixture()
    other_project = project_fixture()

    token = api_token_fixture(%{project_id: project.id, permissions: [:read, :comment, :edit]})

    media = media_fixture(%{project_id: project.id})
    media_fixture(%{project_id: other_project.id})

    # Create a media version
    auth_conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token.value)
      |> post("/api/v2/source_material/new/#{media.slug}", %{
        "url" => "https://atlos.org"
      })

    %{"success" => true, "result" => version} = json_response(auth_conn, 200)

    version_id = version["id"]

    noauth_conn = post(build_conn(), "/api/v2/source_material/metadata/#{version_id}/test", %{})
    assert json_response(noauth_conn, 401) == %{"error" => "invalid token or token not found"}

    metadata = %{
      "foo" => "bar",
      "abc" => [1, 2, 3]
    }

    # This one should work
    auth_conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token.value)
      |> post("/api/v2/source_material/metadata/#{version_id}/test", %{
        "metadata" => metadata
      })

    %{"success" => true, "result" => version} = json_response(auth_conn, 200)
    assert version["metadata"]["test"] == metadata
  end

  test "POST /source_material/upload/:version_id" do
    # Make a temporary file to upload
    Temp.track!()
    {:ok, fd, file_path} = Temp.open("test-file")
    IO.write(fd, "some content for the file")
    File.close(fd)

    # Create a Plug upload struct
    upload = %Plug.Upload{
      content_type: "text/plain",
      filename: "test-file.txt",
      path: file_path
    }

    project = project_fixture()
    other_project = project_fixture()

    underpermissioned_token =
      api_token_fixture(%{project_id: project.id, permissions: [:read, :comment]})

    token = api_token_fixture(%{project_id: project.id, permissions: [:read, :comment, :edit]})

    other_token =
      api_token_fixture(%{project_id: other_project.id, permissions: [:read, :comment, :edit]})

    media = media_fixture(%{project_id: project.id})
    media_fixture(%{project_id: other_project.id})

    # Create a media version
    auth_conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token.value)
      |> post("/api/v2/source_material/new/#{media.slug}", %{
        "url" => "https://atlos.org"
      })

    %{"success" => true, "result" => version} = json_response(auth_conn, 200)

    version_id = version["id"]

    # Quickly check that permission validation is working
    noauth_conn = post(build_conn(), "/api/v2/source_material/upload/#{version_id}", %{})
    assert json_response(noauth_conn, 401) == %{"error" => "invalid token or token not found"}

    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> underpermissioned_token.value)
      |> post("/api/v2/source_material/upload/#{version_id}", %{})

    assert json_response(conn, 401) == %{"error" => "media version not found or unauthorized"}

    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> other_token.value)
      |> post("/api/v2/source_material/upload/#{version_id}", %{})

    assert json_response(conn, 401) == %{"error" => "media version not found or unauthorized"}

    # Upload the file to the media version
    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token.value)
      |> post("/api/v2/source_material/upload/#{version_id}", %{
        "title" => "Example API Upload",
        "file" => upload
      })

    %{"success" => true, "result" => _} = json_response(conn, 200)
  end

  test "GET /source_material/:id" do
    project = project_fixture()
    other_project = project_fixture()

    token = api_token_fixture(%{project_id: project.id, permissions: [:read, :comment, :edit]})

    other_token =
      api_token_fixture(%{project_id: other_project.id, permissions: [:read, :comment, :edit]})

    media = media_fixture(%{project_id: project.id})
    media_fixture(%{project_id: other_project.id})

    # Create a media version
    auth_conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token.value)
      |> post("/api/v2/source_material/new/#{media.slug}", %{
        "url" => "https://atlos.org"
      })

    %{"success" => true, "result" => version} = json_response(auth_conn, 200)

    version_id = version["id"]

    # Quickly check that permission validation is working
    noauth_conn = get(build_conn(), "/api/v2/source_material/#{version_id}", %{})
    assert json_response(noauth_conn, 401) == %{"error" => "invalid token or token not found"}

    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> other_token.value)
      |> get("/api/v2/source_material/#{version_id}", %{})

    assert json_response(conn, 401) == %{"error" => "media version not found or unauthorized"}

    # Upload the file to the media version
    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token.value)
      |> get("/api/v2/source_material/#{version_id}")

    %{"success" => true, "result" => ^version} = json_response(conn, 200)
  end

  test "POST /incidents/new" do
    project = project_fixture()

    underpermissioned_token =
      api_token_fixture(%{project_id: project.id, permissions: [:read, :comment]})

    token = api_token_fixture(%{project_id: project.id, permissions: [:read, :comment, :edit]})

    # Create a piece of media
    auth_conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token.value)
      |> post("/api/v2/incidents/new", %{
        "sensitive" => ["Not Sensitive"],
        "description" => "Test incident description",
        "more_info" => "More info about this incident"
      })

    %{"success" => true, "result" => media} = json_response(auth_conn, 200)
    assert media["attr_sensitive"] == ["Not Sensitive"]
    assert media["attr_description"] == "Test incident description"
    assert media["attr_more_info"] == "More info about this incident"

    # Quickly check that permission validation is working
    noauth_conn = post(build_conn(), "/api/v2/incidents/new", %{})
    assert json_response(noauth_conn, 401) == %{"error" => "invalid token or token not found"}

    # Check that underpermissioned tokens can't create incidents
    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> underpermissioned_token.value)
      |> post("/api/v2/incidents/new", %{})

    assert json_response(conn, 401) == %{"error" => "unauthorized"}

    # Check that validation for required attributes is working pt. 1
    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token.value)
      |> post("/api/v2/incidents/new", %{
        "sensitive" => ["Not Sensitive"]
      })

    assert json_response(conn, 401) == %{"error" => %{"attr_description" => "can't be blank"}}

    # Check that validation for required attributes is working pt. 2
    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token.value)
      |> post("/api/v2/incidents/new", %{
        "description" => "Test incident name"
      })

    assert json_response(conn, 401) == %{"error" => %{"attr_sensitive" => "can't be blank"}}

    # Check that validation for required attributes is working pt. 3
    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token.value)
      |> post("/api/v2/incidents/new", %{})

    assert json_response(conn, 401) == %{
             "error" => %{
               "attr_description" => "can't be blank",
               "attr_sensitive" => "can't be blank"
             }
           }

    # Ensure length validation of required attributes is passed in API response
    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token.value)
      |> post("/api/v2/incidents/new", %{
        "description" => "Short",
        "sensitive" => ["Not Sensitive"]
      })

    assert json_response(conn, 401) == %{
             "error" => %{"attr_description" => "should be at least 8 character(s)"}
           }

    # Ensure type validation of required attributes is passed in API response
    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token.value)
      |> post("/api/v2/incidents/new", %{
        "description" => "Test incident description",
        "sensitive" => "Not Sensitive"
      })

    assert json_response(conn, 401) == %{
             "error" => %{"attr_sensitive" => "must be an array of strings"}
           }

    # Ensure type validation of optional attributes is passed in API response
    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token.value)
      |> post("/api/v2/incidents/new", %{
        "description" => "Test incident description",
        "sensitive" => ["Not Sensitive"],
        "more_info" => ["This More Info section is invalid because", "It's in an array"]
      })

    assert json_response(conn, 401) == %{"error" => %{"attr_more_info" => "is invalid"}}

    # Ensure arbitrary optional attribute values are stored correctly
  end

  test "GET /api/v2/project", %{conn: conn} do
    noauth_conn = get(conn, "/api/v2/project")
    assert json_response(noauth_conn, 401) == %{"error" => "invalid token or token not found"}

    project = project_fixture()
    token = api_token_fixture(%{project_id: project.id})

    auth_conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token.value)
      |> get("/api/v2/project")

    %{"success" => true, "result" => result} = json_response(auth_conn, 200)
    assert result["id"] == project.id
    assert result["name"] == project.name
    assert result["code"] == project.code

    attributes = result["attributes"]

    # Core attributes are identified by their name
    status = Enum.find(attributes, &(&1["id"] == "status"))
    assert not is_nil(status)
    assert status["is_custom"] == false
    assert status["type"] == "select"
    assert Enum.member?(status["options"], "In Progress")

    # Project-defined attributes are identified by their UUID, which is what
    # POST /api/v2/update/:slug/:attribute expects
    impact_definition = project.attributes |> Enum.find(&(&1.name == "Impact"))
    impact = Enum.find(attributes, &(&1["id"] == impact_definition.id))
    assert not is_nil(impact)
    assert impact["is_custom"] == true
    assert impact["name"] == "Impact"
    assert impact["options"] == impact_definition.options
  end

  test "deactivated tokens are rejected" do
    project = project_fixture()
    token = api_token_fixture(%{project_id: project.id})

    {:ok, deactivated} = Platform.API.deactivate_api_token(token)
    assert deactivated.is_active == false

    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> deactivated.value)
      |> get("/api/v2/incidents")

    assert json_response(conn, 401) == %{"error" => "invalid token or token not found"}
  end

  test "POST /api/v2/source_material/new/:slug accepts boolean archive param" do
    project = project_fixture()
    token = api_token_fixture(%{project_id: project.id, permissions: [:read, :comment, :edit]})
    media = media_fixture(%{project_id: project.id})

    auth_conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token.value)
      |> post("/api/v2/source_material/new/#{media.slug}", %{
        "url" => "https://atlos.org",
        "archive" => true
      })

    %{"success" => true, "result" => version} = json_response(auth_conn, 200)
    assert version["upload_type"] == "direct"
  end

  test "GET /api/v2/updates returns distinct old and new values" do
    project = project_fixture()
    token = api_token_fixture(%{project_id: project.id, permissions: [:read, :comment, :edit]})
    media = media_fixture(%{project_id: project.id})
    original_description = media.attr_description

    auth_conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token.value)
      |> post("/api/v2/update/#{media.slug}/description", %{
        "message" => "test",
        "value" => "new description"
      })

    assert json_response(auth_conn, 200) == %{"success" => true}

    auth_conn =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token.value)
      |> get("/api/v2/updates")

    %{"results" => results} = json_response(auth_conn, 200)
    update = Enum.find(results, &(&1["type"] == "update_attribute"))

    assert update["new_value"]["attr_description"] == "new description"
    assert update["old_value"]["attr_description"] == original_description
  end

  test "POST /api/v2/incidents/new is refused clearly in read-only mode" do
    project = project_fixture()
    token = api_token_fixture(%{project_id: project.id, permissions: [:read, :comment, :edit]})
    Platform.SecurityFixtures.security_mode_fixture(%{mode: :read_only})

    # The security mode is cached across tests
    Memoize.invalidate()
    on_exit(&Memoize.invalidate/0)

    response =
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token.value)
      |> post("/api/v2/incidents/new", %{
        "description" => "a test incident",
        "sensitive" => ["Not Sensitive"]
      })
      |> json_response(401)

    assert %{"project_id" => message} = response["error"]
    assert map_size(response["error"]) == 1
    assert message =~ "read-only mode"
    assert Platform.Material.list_media() == []
  end

  describe "project attribute values of the wrong type" do
    setup do
      owner = Platform.AccountsFixtures.user_fixture()
      project = project_fixture(%{}, owner: owner)

      {:ok, project} =
        Platform.Projects.update_project(project, %{
          attributes:
            Enum.map(project.attributes, &Map.from_struct/1) ++
              [
                %{name: "Seen on", type: :date, enabled: true},
                %{name: "Notes", type: :text, enabled: true}
              ]
        })

      token = api_token_fixture(%{project_id: project.id, permissions: [:read, :comment, :edit]})

      attribute = fn name -> Enum.find(project.attributes, &(&1.name == name)) end

      post_json = fn path, body ->
        build_conn()
        |> put_req_header("authorization", "Bearer " <> token.value)
        |> put_req_header("content-type", "application/json")
        |> post(path, Jason.encode!(body))
      end

      %{
        owner: owner,
        project: project,
        token: token,
        attribute: attribute,
        post_json: post_json,
        media: media_fixture(%{project_id: project.id})
      }
    end

    defp project_attribute_value(media, attribute) do
      Material.get_media!(media.id).project_attributes
      |> Enum.find_value(&(&1.id == attribute.id && &1.value))
    end

    @date_error "Verify the date is valid. Date must include a year, month, and day."

    test "are refused when updating and creating incidents", context do
      %{media: media, attribute: attribute, post_json: post_json} = context

      for {name, bad, error} <- [
            {"Seen on", "2024-02-30", @date_error},
            {"Seen on", "2024-03-00", @date_error},
            {"Seen on", "March", @date_error},
            {"Seen on", ["2024-02-28"], @date_error},
            {"Seen on", %{"day" => "30", "month" => "2", "year" => "2024"}, @date_error},
            {"Notes", ["a"], "is invalid"},
            {"Notes", %{"a" => 1}, "is invalid"},
            {"Notes", 5, "is invalid"},
            {"Impact", "Structure", "must be an array of strings"}
          ] do
        id = attribute.(name).id
        conn = post_json.("/api/v2/update/#{media.slug}/#{id}", %{value: bad})
        assert conn |> json_response(401) |> inspect() =~ error

        conn =
          post_json.("/api/v2/incidents/new", %{
            "description" => "a new incident",
            "sensitive" => ["Not Sensitive"],
            id => bad
          })

        assert conn |> json_response(401) |> inspect() =~ error
        assert project_attribute_value(media, attribute.(name)) == nil
      end

      assert Platform.Updates.list_updates() == []
    end

    test "don't get in the way of valid values and clearing", context do
      %{media: media, attribute: attribute, post_json: post_json} = context

      for {name, value} <- [{"Seen on", "2024-02-29"}, {"Notes", "some text"}] do
        path = "/api/v2/update/#{media.slug}/#{attribute.(name).id}"

        assert json_response(post_json.(path, %{value: value}), 200)
        assert project_attribute_value(media, attribute.(name)) == value
        assert json_response(post_json.(path, %{value: ""}), 200)
        assert project_attribute_value(media, attribute.(name)) == nil
      end
    end

    test "don't break pages or exports if they are already stored", context do
      %{owner: owner, project: project, media: media, attribute: attribute} = context

      for {name, bad} <- [
            {"Seen on", ["2024"]},
            {"Seen on", %{"key" => "zeroth"}},
            {"Seen on", "2024-02-30"},
            {"Notes", ["first"]},
            {"Notes", %{"key" => "second"}}
          ] do
        # Values are now verified when saved, so replace a valid one in the database
        placeholder = if name == "Seen on", do: "2000-01-01", else: "placeholder"
        path = "/api/v2/update/#{media.slug}/#{attribute.(name).id}"
        assert json_response(context.post_json.(path, %{value: placeholder}), 200)

        for {table, column} <- [{"media", "project_attributes"}, {"updates", "new_value"}] do
          Platform.Repo.query!(
            "UPDATE #{table} SET #{column} = replace(#{column}::text, $1, $2)::jsonb",
            [Jason.encode!(placeholder), Jason.encode!(bad)]
          )
        end

        assert project_attribute_value(media, attribute.(name)) == bad
      end

      Memoize.invalidate()

      session = Platform.Accounts.generate_user_session_token(owner)

      conn = fn ->
        build_conn()
        |> Phoenix.ConnTest.init_test_session(%{})
        |> Plug.Conn.put_session(:user_token, session)
      end

      for path <- [
            "/incidents/#{media.slug}",
            "/incidents/#{media.slug}/update/#{attribute.("Seen on").id}",
            "/incidents/#{media.slug}/update/#{attribute.("Notes").id}",
            "/projects/#{project.id}",
            "/incidents?display=table",
            "/home"
          ] do
        assert html_response(get(conn.(), path), 200)
      end

      html = html_response(get(conn.(), "/incidents/#{media.slug}"), 200)
      assert html =~ "2024-02-30"
      assert html =~ "second"

      assert response(post(conn.(), "/export/incidents", %{"project_id" => project.id}), 200) =~
               "2024-02-30"

      # And they can be corrected
      path = "/api/v2/update/#{media.slug}/#{attribute.("Seen on").id}"
      assert json_response(context.post_json.(path, %{value: "2024-02-28"}), 200)
      assert html_response(get(conn.(), "/incidents/#{media.slug}"), 200) =~ "28 February 2024"

      # The edit form still shows valid dates, for both project and core attributes
      path = "/api/v2/update/#{media.slug}/date"
      assert json_response(context.post_json.(path, %{value: "2024-02-27"}), 200)

      for {id, value} <- [{attribute.("Seen on").id, "2024-02-28"}, {"date", "2024-02-27"}] do
        assert html_response(get(conn.(), "/incidents/#{media.slug}/update/#{id}"), 200) =~
                 ~s(value="#{value}")
      end
    end
  end

  test "creating an incident in read-only mode keeps the project attribute values" do
    project = project_fixture()
    attribute = Enum.find(project.attributes, &(&1.name == "Impact"))
    token = api_token_fixture(%{project_id: project.id, permissions: [:read, :comment, :edit]})
    Platform.SecurityFixtures.security_mode_fixture(%{mode: :read_only})
    Memoize.invalidate()
    on_exit(&Memoize.invalidate/0)

    value = Enum.take(attribute.options, 1)

    {:error, changeset} =
      Material.create_media_audited(token, %{
        "attr_description" => "a test incident",
        "attr_sensitive" => ["Not Sensitive"],
        "project_id" => project.id,
        "project_attributes" => %{
          "0" => %{"id" => attribute.id, "value" => value, "project_id" => project.id}
        }
      })

    # The form renders its fields, and what was typed in them, from these
    values = changeset.changes.project_attributes
    assert length(values) == length(project.attributes)
    assert Enum.any?(values, &(Ecto.Changeset.get_field(&1, :value) == value))
    assert Enum.all?(values, &(&1.errors == []))
    assert Keyword.keys(changeset.errors) == [:project_id]
  end

  test "POST /api/v2/incidents/new checks every core attribute" do
    project = project_fixture()
    token = api_token_fixture(%{project_id: project.id, permissions: [:read, :comment, :edit]})

    create = fn attributes ->
      build_conn()
      |> put_req_header("authorization", "Bearer " <> token.value)
      |> post(
        "/api/v2/incidents/new",
        Map.merge(
          %{"description" => "a test incident", "sensitive" => ["Not Sensitive"]},
          attributes
        )
      )
    end

    assert %{"error" => %{"attr_status" => _}} =
             json_response(create.(%{"status" => "Bogus"}), 401)

    assert %{"error" => %{"attr_time" => _}} = json_response(create.(%{"time" => "late"}), 401)
    assert Material.list_media() == []

    assert json_response(create.(%{"status" => "In Progress", "time" => "10:30:00"}), 200)
    assert [%{attr_status: "In Progress", attr_time: ~T[10:30:00]}] = Material.list_media()
  end
end
