defmodule Platform.PublishingTest do
  use Platform.DataCase, async: true

  import Ecto.Query
  import Platform.AccountsFixtures
  import Platform.ProjectsFixtures

  alias Platform.Material
  alias Platform.Material.{Media, MediaAssignment, MediaVersion}
  alias Platform.Projects.{Project, ProjectAttribute}
  alias Platform.Publishing
  alias Platform.Publishing.{PublicSite, Settings}
  alias Platform.Updates

  setup do
    owner = user_fixture()
    project = project_fixture(%{code: "PUB", name: "Public name"}, owner: owner)

    {:ok, project} =
      project
      |> Ecto.Changeset.change()
      |> Ecto.Changeset.put_embed(:attributes, [
        %ProjectAttribute{name: "Findings", type: :text},
        %ProjectAttribute{name: "Internal notes", type: :text},
        %ProjectAttribute{name: "Retired", type: :text, enabled: false}
      ])
      |> Repo.update()

    [findings, internal, retired] = Enum.map(project.attributes, & &1.id)

    %{owner: owner, project: project, findings: findings, internal: internal, retired: retired}
  end

  defp settings(attrs \\ %{}) do
    {:ok, settings} = %{source_media: :files} |> Map.merge(attrs) |> Settings.new()
    settings
  end

  defp build!(context, attrs \\ %{}) do
    {:ok, site} = Publishing.build(context.project, settings(attrs), context.owner)
    site
  end

  # Writes directly to the database, so tests can set up any state.
  defp incident(project, changes \\ %{}, custom \\ %{}) do
    {:ok, media} =
      Material.create_media(%{
        attr_description: "A public description",
        attr_sensitive: ["Not Sensitive"],
        project_id: project.id
      })

    values =
      for {id, value} <- custom,
          do: %Media.ProjectAttributeValue{id: id, project_id: project.id, value: value}

    %{Repo.get!(Media, media.id) | project_attributes: []}
    |> Ecto.Changeset.change(Map.merge(%{attr_status: "Completed"}, Map.new(changes)))
    |> Ecto.Changeset.put_embed(:project_attributes, values)
    |> Repo.update!()
  end

  defp version(media, scoped_id, changes \\ %{}) do
    struct!(
      %MediaVersion{
        media_id: media.id,
        scoped_id: scoped_id,
        status: :complete,
        upload_type: :direct,
        source_url: "https://source.example/#{scoped_id}",
        artifacts: [artifact("photo.jpg")]
      },
      changes
    )
    |> Repo.insert!()
  end

  defp artifact(file_location, changes \\ %{}) do
    struct!(
      %MediaVersion.MediaVersionArtifact{
        id: Ecto.UUID.generate(),
        file_location: file_location,
        file_hash_sha256: "hash",
        file_size: 1,
        mime_type: "image/jpeg",
        type: :media
      },
      changes
    )
  end

  defp dump(term),
    do: inspect(term, limit: :infinity, printable_limit: :infinity, structs: false)

  # Everything that would end up on the site. File copies are instructions to the
  # exporter, so only their public path counts.
  defp public_dump(site),
    do: dump({site.project, site.page, site.incidents, Enum.map(site.files, & &1.path)})

  describe "leaks" do
    test "nothing private reaches the public record", context do
      %{owner: owner, project: project} = context

      member =
        user_fixture(%{username: "SECRETusername", email: "SECRETemail@example.com"})
        |> Ecto.Changeset.change(bio: "SECRETbio", flair: "SECRETflair")
        |> Repo.update!()

      {:ok, _} =
        Platform.Projects.create_project_membership(%{
          project_id: project.id,
          username: member.username,
          role: :editor
        })

      media =
        incident(
          project,
          %{
            attr_tags: ["SECRETtag"],
            attr_more_info: "SECRETmoreinfo",
            attr_general_location: "SECRETlocation",
            auto_metadata: %{"key" => "SECRETautometadata"}
          },
          %{
            context.findings => "Public finding",
            context.internal => "SECRETinternal",
            context.retired => "SECRETretired"
          }
        )

      Repo.insert!(%MediaAssignment{media_id: media.id, user_id: member.id})

      {:ok, _} =
        media
        |> Updates.change_from_comment(member, %{"explanation" => "SECRETcomment"})
        |> Updates.create_update_from_changeset()

      # Only now, because frozen incidents don't accept comments
      media |> Ecto.Changeset.change(attr_restrictions: ["Frozen"]) |> Repo.update!()

      token =
        Platform.APIFixtures.api_token_fixture(%{project_id: project.id, name: "SECRETtoken"})

      version(media, 1, %{
        client_name: "SECRETclientname",
        metadata: %{"key" => "SECRETmetadata"},
        artifacts: [
          artifact("SECRETfilename.JPG", %{
            title: "SECRETtitle",
            file_hash_sha256: "SECREThash",
            perceptual_hashes: %{"key" => "SECRETperceptual"},
            uploading_token_id: token.id
          }),
          artifact("SECRETarchive.wacz", %{type: :wacz}),
          artifact("SECRETother.bin", %{type: :other})
        ]
      })

      version(media, 2, %{visibility: :hidden, source_url: "https://x.example/SECRETminimized"})
      version(media, 3, %{visibility: :removed, source_url: "https://x.example/SECRETremoved"})

      incident(project, %{attr_description: "SECRETdeleted", deleted: true})
      incident(project, %{attr_description: "SECREThidden", attr_restrictions: ["Hidden"]})
      incident(project, %{attr_description: "SECRETunfinished", attr_status: "In Progress"})

      incident(project, %{
        attr_description: "SECRETpersonal",
        attr_sensitive: ["Personal Information Visible"]
      })

      incident(project_fixture(), %{attr_description: "SECRETotherproject"})

      # Make sure that the secrets really are there to be leaked
      planted =
        dump([
          Material.get_full_media_by_slug(media.slug),
          Repo.all(Media),
          Repo.all(MediaVersion)
        ])

      for secret <-
            ~w(username email bio flair tag moreinfo location autometadata internal retired
               comment token clientname metadata filename title hash perceptual archive other
               minimized removed deleted hidden unfinished personal otherproject) do
        assert planted =~ "SECRET" <> secret, "SECRET#{secret} was not planted"
      end

      site = build!(context, %{custom_field_ids: [context.findings]})
      public = public_dump(site)

      refute public =~ ~r/secret/i
      refute public =~ owner.username
      refute public =~ "Completed"
      refute public =~ "Frozen"

      assert public =~ "Public name"
      assert public =~ "A public description"
      assert public =~ "Public finding"
      assert public =~ "https://source.example/1"
      assert length(site.incidents) == 1
    end

    test "adding to the public record is a deliberate act" do
      # If this fails, you are about to publish something new. Check that it is
      # safe for anyone to read, extend the test above, then update this list.
      assert keys(PublicSite) == [:files, :header_url, :incidents, :left_out, :page, :project]

      assert keys(PublicSite.Page) ==
               [
                 :corrections_contact,
                 :header_image,
                 :intro,
                 :map_provider,
                 :map_style_url,
                 :published_on
               ]

      assert keys(PublicSite.Project) == [:code, :color, :description, :name]

      assert keys(PublicSite.Incident) ==
               [:description, :display_id, :fields, :graphic, :slug, :sources]

      assert keys(PublicSite.Field) == [:id, :label, :position, :type, :value]
      assert keys(PublicSite.Source) == [:files, :number, :url]
      assert keys(PublicSite.File) == [:kind, :path, :thumbnail]

      assert Settings.core_fields() ==
               [:date, :time, :geolocation, :geolocation_resolution, :more_info]
    end

    defp keys(module), do: module.__struct__() |> Map.from_struct() |> Map.keys() |> Enum.sort()

    test "text that names an Atlos user blocks the build", context do
      member = user_fixture()

      media =
        incident(
          context.project,
          %{attr_description: "Found by @#{String.upcase(member.username)}"},
          %{
            context.findings => "Ask [[@#{member.username}]] or #{member.email}",
            context.internal => "@#{context.owner.username}"
          }
        )

      id = "PUB-#{media.slug}"

      assert {:error, {:mentions, mentions}} =
               Publishing.build(
                 context.project,
                 settings(%{custom_field_ids: [context.findings]}),
                 context.owner
               )

      assert Enum.sort(mentions) ==
               Enum.sort([
                 %{incident: id, field: "Description", name: String.upcase(member.username)},
                 %{incident: id, field: "Findings", name: member.username},
                 %{incident: id, field: "Findings", name: member.email}
               ])
    end

    test "handles and addresses from elsewhere do not block the build", context do
      incident(context.project, %{
        attr_description: "Posted by @someoneelsewhere, press@example.org"
      })

      assert length(build!(context).incidents) == 1
    end
  end

  describe "choosing incidents" do
    test "scopes", context do
      done = incident(context.project)
      open = incident(context.project, %{attr_status: "To Do"})
      hidden = incident(context.project, %{attr_restrictions: ["Hidden"]})

      slugs = fn attrs ->
        build!(context, attrs).incidents |> Enum.map(& &1.slug) |> Enum.sort()
      end

      assert slugs.(%{}) == [done.slug]
      assert slugs.(%{statuses: ["To Do"]}) == [open.slug]
      assert slugs.(%{incident_scope: :all}) == Enum.sort([done.slug, open.slug])

      assert slugs.(%{incident_scope: :selected, incident_ids: [open.id, hidden.id]}) ==
               [open.slug]
    end

    test "incidents showing personal information are added one by one", context do
      media = incident(context.project, %{attr_sensitive: ["Personal Information Visible"]})

      assert build!(context, %{incident_scope: :all}).incidents == []

      assert build!(context, %{incident_scope: :selected, incident_ids: [media.id]}).incidents ==
               []

      assert [%{slug: slug}] =
               build!(context, %{personal_information_incident_ids: [media.id]}).incidents

      assert slug == media.slug
    end

    test "graphic incidents are flagged", context do
      incident(context.project, %{attr_sensitive: ["Graphic Violence"]})
      assert [%{graphic: true}] = build!(context).incidents
    end
  end

  test "publishes only the fields that were picked, and skips empty ones", context do
    incident(
      context.project,
      %{
        attr_date: ~D[2026-01-02],
        attr_more_info: "More",
        attr_geolocation: %Geo.Point{coordinates: {13.5, 55.25}, srid: 4326}
      },
      %{context.findings => "Finding", context.internal => ""}
    )

    values = fn attrs ->
      [incident] = build!(context, attrs).incidents
      Map.new(incident.fields, &{&1.label, &1.value})
    end

    assert values.(%{}) == %{
             "Date" => ~D[2026-01-02],
             "Geolocation" => %{lat: 55.25, lon: 13.5}
           }

    assert values.(%{
             core_fields: [:more_info],
             custom_field_ids: [context.findings, context.internal, context.retired]
           }) == %{"More Info" => "More", "Findings" => "Finding"}
  end

  describe "source media" do
    setup context do
      media = incident(context.project)
      version(media, 1, %{visibility: :removed})
      version(media, 2, %{artifacts: [artifact("a.JPG"), artifact("weird.name/../x")]})
      version(media, 3, %{source_url: nil, upload_type: :user_provided})
      version(media, 4, %{status: :error})
      %{media: media}
    end

    test "as files, numbered without gaps", context do
      site = build!(context, %{source_media: :files})
      [%{sources: sources}] = site.incidents
      dir = "media/#{context.media.slug}"

      assert Enum.map(sources, &{&1.number, &1.url, Enum.map(&1.files, fn f -> f.path end)}) == [
               {1, "https://source.example/2", ["#{dir}/1-1.jpg", "#{dir}/1-2.jpg"]},
               {2, nil, ["#{dir}/2-1.jpg"]},
               {3, "https://source.example/4", []}
             ]

      assert Enum.map(site.files, & &1.path) ==
               ["#{dir}/1-1.jpg", "#{dir}/1-2.jpg", "#{dir}/2-1.jpg"]

      assert hd(site.files).file_location == "a.JPG"
    end

    test "as links, leaving out uploads that have nowhere to link to", context do
      site = build!(context, %{source_media: :links})
      [%{sources: sources}] = site.incidents

      assert Enum.map(sources, &{&1.number, &1.url, &1.files}) == [
               {1, "https://source.example/2", []},
               {2, "https://source.example/4", []}
             ]

      assert site.files == []
    end
  end

  describe "settings" do
    test "the owner has to choose between files and links" do
      assert {:error, changeset} = Settings.new(%{})
      assert %{source_media: ["can't be blank"]} = errors_on(changeset)
    end

    test "private core fields cannot be picked" do
      for field <- [:status, :assignments, :tags, :restrictions, :sensitive] do
        assert {:error, _} = Settings.new(%{source_media: :links, core_fields: [field]})
      end
    end
  end

  test "only owners can build a site", context do
    for role <- [:manager, :editor, :viewer, :data_only_viewer] do
      user = user_fixture()

      {:ok, _} =
        Platform.Projects.create_project_membership(%{
          project_id: context.project.id,
          username: user.username,
          role: role
        })

      assert Publishing.build(context.project, settings(), user) == {:error, :unauthorized}
    end

    assert Repo.exists?(from(p in Project, where: p.id == ^context.project.id))
  end
end
