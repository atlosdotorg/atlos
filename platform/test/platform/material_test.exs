defmodule Platform.MaterialTest do
  use Platform.DataCase, async: true

  alias Platform.Projects
  alias Platform.Material
  alias Platform.Updates
  alias Platform.Accounts

  import Platform.MaterialFixtures
  import Platform.AccountsFixtures
  import Platform.ProjectsFixtures

  describe "media" do
    alias Platform.Material.Media

    @invalid_attrs %{attr_description: nil, slug: nil}

    test "list_media/0 returns all media" do
      media = media_fixture()
      listed = Material.list_media()
      assert length(listed) == 1

      id = media.id
      desc = media.attr_description
      assert [%{id: ^id, attr_description: ^desc}] = listed
    end

    test "get_media!/1 returns the media with given id" do
      media = media_fixture()
      assert Material.get_media!(media.id).id == media.id
    end

    test "create_media/1 with valid data creates a media" do
      valid_attrs = %{
        attr_description: "some description",
        attr_sensitive: ["Not Sensitive"],
        project_id: project_fixture().id
      }

      assert {:ok, %Media{} = media} = Material.create_media(valid_attrs)
      assert media.attr_description == "some description"
      assert media.attr_sensitive == ["Not Sensitive"]
    end

    test "create_media/1 with invalid data returns error changeset" do
      assert {:error, %Ecto.Changeset{}} = Material.create_media(@invalid_attrs)
    end

    test "update_media/2 with valid data updates the media" do
      media = media_fixture()
      update_attrs = %{attr_description: "some updated description"}

      assert {:ok, %Media{} = media} = Material.update_media(media, update_attrs)
      assert media.attr_description == "some updated description"
    end

    test "update_media/2 with invalid data returns error changeset" do
      media_id = media_fixture().id
      media = Material.get_media!(media_id)
      assert {:error, %Ecto.Changeset{}} = Material.update_media(media, @invalid_attrs)
      assert media == Material.get_media!(media.id)
    end

    test "delete_media/1 deletes the media" do
      media = media_fixture()
      assert {:ok, %Media{}} = Material.delete_media(media)
      assert_raise Ecto.NoResultsError, fn -> Material.get_media!(media.id) end
    end

    test "change_media/1 returns a media changeset" do
      media = media_fixture()
      assert %Ecto.Changeset{} = Material.change_media(media)
    end
  end

  describe "media_versions" do
    alias Platform.Material.MediaVersion

    @invalid_attrs %{
      source_url: nil,
      status: :other
    }

    test "list_media_versions/0 returns all media_versions" do
      media_version = media_version_fixture()
      assert hd(Material.list_media_versions()).id == media_version.id
    end

    test "get_media_version!/1 returns the media_version with given id" do
      media_version = media_version_fixture()
      assert Material.get_media_version!(media_version.id).id == media_version.id
    end

    test "get_media_version_by_source_url/1 returns the media_version with right source URL" do
      media_version = media_version_fixture(%{source_url: "https://atlos.org"})
      results = Material.get_media_versions_by_source_url("https://atlos.org")
      assert length(results) == 1
      assert hd(results).id == media_version.id

      assert Enum.empty?(Material.get_media_versions_by_source_url("https://atlos.org/invalid"))
    end

    test "create_media_version/1 with valid data creates a media_version" do
      valid_attrs = %{
        source_url: "some source_url",
        type: :image
      }

      media = media_fixture()

      assert {:ok, %MediaVersion{} = media_version} =
               Material.create_media_version(media, valid_attrs)

      assert media_version.source_url == "some source_url"
    end

    test "create_media_version/1 with invalid data returns error changeset" do
      assert {:error, %Ecto.Changeset{}} =
               Material.create_media_version(media_fixture(), @invalid_attrs)
    end

    test "update_media_version/2 with valid data updates the media_version" do
      media_version = media_version_fixture()

      update_attrs = %{
        source_url: "some updated source_url"
      }

      assert {:ok, %MediaVersion{} = media_version} =
               Material.update_media_version(media_version, update_attrs)

      assert media_version.source_url == "some updated source_url"
    end

    test "update_media_version/2 with invalid data returns error changeset" do
      media_version = media_version_fixture()

      assert {:error, %Ecto.Changeset{}} =
               Material.update_media_version(media_version, @invalid_attrs)
    end

    test "delete_media_version/1 deletes the media_version" do
      media_version = media_version_fixture()
      assert {:ok, %MediaVersion{}} = Material.delete_media_version(media_version)
      assert_raise Ecto.NoResultsError, fn -> Material.get_media_version!(media_version.id) end
    end

    test "change_media_version/1 returns a media_version changeset" do
      media_version = media_version_fixture()
      assert %Ecto.Changeset{} = Material.change_media_version(media_version)
    end

    test "a user modifying an attribute (audited) creates an update" do
      user = user_fixture()
      media = media_fixture(%{}, for_user: user)
      attribute = Material.Attribute.get_attribute(:sensitive)

      {:ok, updated} =
        Material.update_media_attribute_audited(media, attribute, user, %{
          "explanation" => "Very important explanation",
          "attr_sensitive" => ["Personal Information Visible"]
        })

      assert updated.attr_sensitive == ["Personal Information Visible"]
      assert [update = %Updates.Update{}] = Updates.get_updates_for_media(media)
      assert update.media_id == media.id
      assert update.user_id == user.id
      assert update.explanation == "Very important explanation"
    end

    test "a user modifying a protected attribute (audited) fails" do
      user = user_fixture()
      media = media_fixture()
      attribute = Material.Attribute.get_attribute(:restrictions)

      assert {:error, changeset} =
               Material.update_media_attribute_audited(media, attribute, user, %{
                 "explanation" => "Very important explanation",
                 "attr_restrictions" => ["Frozen"]
               })

      assert !changeset.valid?
      assert String.contains?(hd(errors_on(changeset).attr_restrictions), "permission")
    end

    test "an admin modifying a protected attribute (audited) works" do
      user = admin_user_fixture()
      media = media_fixture(%{project_id: project_fixture(%{}, owner: user).id})
      attribute = Material.Attribute.get_attribute(:restrictions)

      assert {:ok, updated} =
               Material.update_media_attribute_audited(media, attribute, user, %{
                 "explanation" => "Very important explanation",
                 "attr_restrictions" => ["Frozen"]
               })

      assert updated.attr_restrictions == ["Frozen"]
    end

    test "a user cannot edit frozen media" do
      admin = admin_user_fixture()
      media = media_fixture(%{project_id: project_fixture(%{}, owner: admin).id})
      attribute = Material.Attribute.get_attribute(:restrictions)

      assert {:ok, updated} =
               Material.update_media_attribute_audited(media, attribute, admin, %{
                 "explanation" => "Very important explanation",
                 "attr_restrictions" => ["Frozen"]
               })

      assert updated.attr_restrictions == ["Frozen"]

      user = user_fixture()

      Platform.Projects.create_project_membership(%{
        username: user.username,
        project_id: media.project_id,
        role: :editor
      })

      assert {:error, changeset} =
               Material.update_media_attribute_audited(
                 updated,
                 Material.Attribute.get_attribute(:sensitive),
                 user,
                 %{
                   "explanation" => "Very important explanation",
                   "attr_sensitive" => ["Graphic Violence"]
                 }
               )

      assert !changeset.valid?
      assert String.contains?(errors_on(changeset).attr_sensitive |> Enum.join(), "permission")
    end

    test "normal users cannot edit restricted attributes" do
      admin = admin_user_fixture()
      media = media_fixture(%{project_id: project_fixture(%{}, owner: admin).id})
      user = user_fixture()

      Platform.Projects.create_project_membership(%{
        username: user.username,
        project_id: media.project_id,
        role: :editor
      })

      attribute = Material.Attribute.get_attribute(:restrictions)

      assert {:error, changeset} =
               Material.update_media_attribute_audited(media, attribute, user, %{
                 "explanation" => "Very important explanation",
                 "attr_restrictions" => ["Frozen"]
               })

      assert !changeset.valid?
      assert String.contains?(hd(errors_on(changeset).attr_restrictions), "permission")

      assert {:ok, updated} =
               Material.update_media_attribute_audited(media, attribute, admin, %{
                 "explanation" => "Very important explanation",
                 "attr_restrictions" => ["Frozen"]
               })

      assert updated.attr_restrictions == ["Frozen"]
    end

    test "a muted user cannot edit media" do
      user = user_fixture()
      media = media_fixture(%{}, for_user: user)
      attribute = Material.Attribute.get_attribute(:sensitive)

      assert {:ok, _} =
               Material.update_media_attribute_audited(media, attribute, user, %{
                 "explanation" => "Very important explanation",
                 "attr_sensitive" => ["Personal Information Visible"]
               })

      assert {:ok, modded_user} = Accounts.update_user_admin(user, %{restrictions: [:muted]})

      assert {:error, changeset} =
               Material.update_media_attribute_audited(media, attribute, modded_user, %{
                 "explanation" => "Very important explanation!!!",
                 "attr_sensitive" => ["Not Sensitive"]
               })

      assert String.contains?(hd(errors_on(changeset).attr_sensitive), "permission")
    end

    test "a user can subscribe and unsubscribe to media" do
      user = user_fixture()
      media = media_fixture()

      # Watch the media
      assert 0 == Material.total_subscribed!(media)
      assert nil == Material.get_subscription(media, user)
      assert {:ok, v} = Material.subscribe_user(media, user)
      assert v == Material.get_subscription(media, user)
      assert 1 == Material.total_subscribed!(media)

      Material.unsubscribe_user(media, user)
      assert 0 == Material.total_subscribed!(media)
    end

    test "multiple users can unsubscribe to media" do
      user1 = user_fixture()
      user2 = user_fixture()
      media = media_fixture()

      assert 0 == Material.total_subscribed!(media)
      assert nil == Material.get_subscription(media, user1)
      assert {:ok, w1} = Material.subscribe_user(media, user1)
      assert w1 == Material.get_subscription(media, user1)
      assert 1 == Material.total_subscribed!(media)

      assert {:ok, w2} = Material.subscribe_user(media, user2)
      assert w2 == Material.get_subscription(media, user2)
      assert 2 == Material.total_subscribed!(media)

      assert :ok == Material.unsubscribe_user(media, user1)
      assert 1 == Material.total_subscribed!(media)
    end

    test "list_subscribed_media/1 returns subscribed media" do
      user = user_fixture()
      media1 = media_fixture()
      media2 = media_fixture()

      assert [] == Material.list_subscribed_media(user)
      assert {:ok, _} = Material.subscribe_user(media1, user)
      assert [m1] = Material.list_subscribed_media(user)
      assert m1.id == media1.id
      assert {:ok, _} = Material.subscribe_user(media2, user)
      assert length(Material.list_subscribed_media(user)) == 2
    end

    test "query_media/0 returns all media by default" do
      assert Enum.empty?(Material.query_media())

      Enum.map(1..100, fn _ -> media_fixture() end)
      assert length(Material.query_media()) == 100

      Enum.map(1..100, fn _ -> media_fixture() end)
      assert length(Material.query_media()) == 200
    end

    test "query_media_paginated/1 works with uploaded sorting" do
      assert Enum.empty?(Material.query_media())

      Enum.map(1..25, fn _ -> media_fixture(%{attr_description: "this is earlier"}) end)
      Process.sleep(1000)
      Enum.map(1..25, fn _ -> media_fixture(%{attr_description: "this is later"}) end)

      changeset_desc = Material.MediaSearch.changeset(%{sort: "uploaded_desc"})
      {query_desc, opts_desc} = Material.MediaSearch.search_query(changeset_desc)

      assert hd(Material.query_media_paginated(query_desc, opts_desc).entries).attr_description ==
               "this is later"

      changeset_asc = Material.MediaSearch.changeset(%{sort: "uploaded_asc"})
      {query_asc, opts_asc} = Material.MediaSearch.search_query(changeset_asc)

      assert hd(Material.query_media_paginated(query_asc, opts_asc).entries).attr_description ==
               "this is earlier"
    end

    test "query_media/1 filters by project (custom) attributes" do
      {:ok, project} =
        Platform.Projects.create_project(%{code: "CSTM", name: "Custom"}, nil,
          default_attributes: [
            %Platform.Projects.ProjectAttribute{
              name: "Kind",
              type: :select,
              options: ["Alpha", "Beta"]
            },
            %Platform.Projects.ProjectAttribute{
              name: "Weapons",
              type: :multi_select,
              options: ["Rifle", "Drone", "Tank"]
            },
            %Platform.Projects.ProjectAttribute{name: "Notes", type: :text},
            %Platform.Projects.ProjectAttribute{name: "Seen", type: :date}
          ]
        )

      attrs = Platform.Projects.get_project_attributes(project)

      [kind, weapons, notes, seen] =
        Enum.map(["Kind", "Weapons", "Notes", "Seen"], fn label ->
          Enum.find(attrs, &(&1.label == label))
        end)

      set = fn media, attr, value ->
        {:ok, media} =
          Material.update_media_attribute(media, attr, %{
            "project_attributes" => %{"0" => %{"id" => attr.name, "value" => value}}
          })

        media
      end

      m1 =
        media_fixture(%{project_id: project.id})
        |> set.(kind, "Alpha")
        |> set.(weapons, ["Rifle", "Drone"])
        |> set.(notes, "Seen near the 100% river_bank")
        |> set.(seen, "2024-03-05")

      m2 =
        media_fixture(%{project_id: project.id})
        |> set.(kind, "Beta")
        |> set.(weapons, ["Tank"])
        |> set.(seen, "2024-06-01")

      m3 = media_fixture(%{project_id: project.id})

      search = fn filters ->
        {query, _} =
          Material.MediaSearch.search_query(
            Material.MediaSearch.changeset(%{
              "project_id" => project.id,
              "project_attributes" => filters
            })
          )

        Material.query_media(query) |> Enum.map(& &1.id) |> Enum.sort()
      end

      ids = fn media -> media |> Enum.map(& &1.id) |> Enum.sort() end

      assert search.(%{}) == ids.([m1, m2, m3])
      assert search.(%{kind.name => %{"values" => ["Alpha"]}}) == ids.([m1])
      assert search.(%{kind.name => %{"values" => ["Alpha", "Beta"]}}) == ids.([m1, m2])
      assert search.(%{kind.name => %{"values" => ["[Unset]"]}}) == ids.([m3])
      assert search.(%{kind.name => %{"values" => ["Beta", "[Unset]"]}}) == ids.([m2, m3])
      assert search.(%{weapons.name => %{"values" => ["Drone"]}}) == ids.([m1])
      assert search.(%{weapons.name => %{"values" => ["Drone", "Tank"]}}) == ids.([m1, m2])
      assert search.(%{weapons.name => %{"values" => ["[Unset]"]}}) == ids.([m3])
      assert search.(%{notes.name => %{"text" => "river"}}) == ids.([m1])
      assert search.(%{notes.name => %{"text" => "100%"}}) == ids.([m1])
      assert search.(%{notes.name => %{"text" => "%"}}) == ids.([m1])
      assert search.(%{notes.name => %{"text" => "the_100"}}) == []
      assert search.(%{notes.name => %{"text" => "  "}}) == ids.([m1, m2, m3])
      assert search.(%{seen.name => %{"date_min" => "2024-04-01"}}) == ids.([m2])
      assert search.(%{seen.name => %{"date_max" => "2024-04-01"}}) == ids.([m1])

      assert search.(%{seen.name => %{"date_min" => "2024-01-01", "date_max" => "2024-12-31"}}) ==
               ids.([m1, m2])

      # Filters on different attributes are combined
      assert search.(%{
               kind.name => %{"values" => ["Alpha", "Beta"]},
               weapons.name => %{"values" => ["Tank"]}
             }) == ids.([m2])

      # Invalid filters are ignored
      assert search.(%{"not-a-uuid" => %{"values" => ["Alpha"]}}) == ids.([m1, m2, m3])
      assert search.(%{seen.name => %{"date_min" => "garbage"}}) == ids.([m1, m2, m3])

      # Cleared values and missing attribute data count as unset
      m4 =
        media_fixture(%{project_id: project.id})
        |> set.(weapons, ["Tank"])
        |> set.(weapons, [])
        |> set.(notes, "")

      m5 = media_fixture(%{project_id: project.id})

      {1, _} =
        Repo.update_all(from(m in Material.Media, where: m.id == ^m5.id),
          set: [project_attributes: nil]
        )

      assert search.(%{weapons.name => %{"values" => ["[Unset]"]}}) == ids.([m3, m4, m5])
      assert search.(%{notes.name => %{"values" => ["[Unset]"]}}) == ids.([m2, m3, m4, m5])
      assert search.(%{weapons.name => %{"values" => ["Tank"]}}) == ids.([m2])
      assert search.(%{notes.name => %{"text" => "river"}}) == ids.([m1])
      assert search.(%{seen.name => %{"date_min" => "2000-01-01"}}) == ids.([m1, m2])
    end

    test "query_media/1 ignores malformed project attribute filters" do
      project = project_fixture()
      media = media_fixture(%{project_id: project.id})
      id = Ecto.UUID.generate()

      filters = fn filters ->
        %{"project_id" => project.id, "project_attributes" => filters}
        |> Material.MediaSearch.changeset()
        |> Material.MediaSearch.project_attribute_filters()
      end

      search = fn filters ->
        {query, _} =
          Material.MediaSearch.search_query(
            Material.MediaSearch.changeset(%{
              "project_id" => project.id,
              "project_attributes" => filters
            })
          )

        Material.query_media(query) |> Enum.map(& &1.id)
      end

      for malformed <- [
            "string",
            ["list"],
            %{"not-a-uuid" => %{"text" => "a"}},
            %{id => nil},
            %{id => ["a"]},
            %{id => %{"values" => "a", "text" => ["a"], "date_min" => %{}, "date_max" => 1}},
            %{id => %{"values" => [nil, 1, "", %{}, ["a"]], "text" => " "}},
            %{id => %{"values" => ["\0"], "text" => "\0", "date_min" => "\0"}}
          ] do
        assert filters.(malformed) == %{}
        assert search.(malformed) == [media.id]
      end

      # Postgres does not support null bytes
      assert %{^id => %{values: ["ab"], text: "cd"}} =
               filters.(%{id => %{"values" => ["a\0b"], "text" => "c\0d"}})

      assert search.(%{id => %{"values" => ["a\0b"], "text" => "c\0d"}}) == []

      # The size of the query is limited
      values = Enum.map(1..1000, &to_string/1)
      many = Map.new(1..200, fn _ -> {Ecto.UUID.generate(), %{"values" => values}} end)
      assert map_size(filters.(many)) == 32
      assert search.(many) == []
    end

    test "query_media/1 only matches valid dates and handles NULL project attributes" do
      {:ok, project} =
        Projects.create_project(%{code: "DATES", name: "Dates"}, nil,
          default_attributes: [%Projects.ProjectAttribute{name: "Seen", type: :date}]
        )

      [%{name: seen}] = Projects.get_project_attributes(project)

      [iso, formatted, slashes, short, map, null] =
        for value <- [
              "2024-03-05",
              "05 March 2024",
              "3/5/2024",
              "2024-3-5",
              %{"day" => "5", "month" => "3", "year" => "2024"},
              :null
            ] do
          media = media_fixture(%{project_id: project.id})

          stored =
            if value == :null,
              do: nil,
              else: [%{"id" => seen, "project_id" => project.id, "value" => value}]

          Repo.query!("UPDATE media SET project_attributes = $1 WHERE id = $2", [
            stored,
            Ecto.UUID.dump!(media.id)
          ])

          media.id
        end

      ids = fn filter ->
        {query, _} =
          Material.MediaSearch.search_query(
            Material.MediaSearch.changeset(%{
              "project_id" => project.id,
              "project_attributes" => %{seen => filter}
            })
          )

        query |> Material.query_media() |> Enum.map(& &1.id) |> Enum.sort()
      end

      assert ids.(%{"date_min" => "2024-03-05", "date_max" => "2024-03-05"}) == [iso]
      assert ids.(%{"date_max" => "2020-01-01"}) == []
      assert ids.(%{"date_min" => "2024-03-06"}) == []
      assert ids.(%{"values" => ["[Unset]"]}) == [null]

      assert ids.(%{}) == Enum.sort([iso, formatted, slashes, short, map, null])
    end

    test "bulk_import_change/2 accepts dates formatted by exports" do
      {:ok, project} =
        Projects.create_project(%{code: "DATES", name: "Dates"}, nil,
          default_attributes: [%Projects.ProjectAttribute{name: "Seen", type: :date}]
        )

      for {value, expected} <- [
            {Platform.Utils.format_date("2024-03-05"), "2024-03-05"},
            {"2024-03-05", "2024-03-05"},
            {"30 February 2024", "30 February 2024"},
            {"", nil}
          ] do
        changeset =
          Material.bulk_import_change(
            %{
              "description" => "An incident to import",
              "sensitive" => "Not Sensitive",
              "status" => "To Do",
              "seen" => value
            },
            project
          )

        media = Ecto.Changeset.apply_changes(changeset)
        assert Enum.find_value(media.project_attributes, & &1.value) == expected
      end
    end

    test "deleted incidents can only be searched by project managers and owners" do
      owner = user_fixture()
      viewer = user_fixture()
      {:ok, project} = Projects.create_project(%{code: "DEL", name: "Deleted"}, owner)

      {:ok, _} =
        Projects.create_project_membership(%{
          username: viewer.username,
          project_id: project.id,
          role: :viewer
        })

      media = media_fixture(%{project_id: project.id})
      {:ok, _} = Material.soft_delete_media_audited(media, owner)

      {query, opts} =
        Material.MediaSearch.search_query(
          Material.MediaSearch.changeset(%{"deleted" => "true", "project_id" => project.id})
        )

      ids = fn user ->
        query |> Material.query_media(opts ++ [for_user: user]) |> Enum.map(& &1.id)
      end

      assert ids.(owner) == [media.id]
      assert ids.(viewer) == []
    end

    test "query_media/1 project attribute filters match a naive implementation" do
      :rand.seed(:exsss, {1, 2, 3})

      options = ["Alpha", "Beta", "O'Brien \"q\"", "back\\slash", "漢字 é", "a,b", "Alph"]

      texts = [
        "",
        "river",
        "RIVER bank",
        "100%",
        "a_b",
        "back\\slash",
        "\"quoted\"",
        "漢字",
        "null"
      ]

      dates = ["2023-12-31", "2024-01-01", "2024-02-29", "2024-03-01", "2025-01-01"]

      {:ok, project} =
        Projects.create_project(%{code: "FUZZ", name: "Fuzz"}, nil,
          default_attributes: [
            %Projects.ProjectAttribute{name: "Select", type: :select, options: options},
            %Projects.ProjectAttribute{name: "Multi", type: :multi_select, options: options},
            %Projects.ProjectAttribute{name: "Text", type: :text},
            %Projects.ProjectAttribute{name: "Date", type: :date}
          ]
        )

      [select, multi, text, date] =
        project |> Projects.get_project_attributes() |> Enum.map(& &1.name)

      some = fn list -> Enum.take_random(list, :rand.uniform(3)) end

      # Written directly, to cover missing attributes and values that forms can't produce
      media =
        for _ <- 1..60 do
          values =
            %{
              select => Enum.random([nil, "" | options]),
              multi => Enum.random([nil, [], some.(options), some.(options), some.(options)]),
              text => Enum.random([nil | texts]),
              date => Enum.random([nil, "" | dates])
            }
            |> Enum.reject(fn _ -> :rand.uniform(6) == 1 end)
            |> Map.new()

          media = media_fixture(%{project_id: project.id})

          stored =
            Enum.map(values, fn {id, value} ->
              %{"id" => id, "project_id" => project.id, "value" => value}
            end)

          Repo.query!("UPDATE media SET project_attributes = $1 WHERE id = $2", [
            stored,
            Ecto.UUID.dump!(media.id)
          ])

          {media.id, values}
        end

      matches_values? = fn value, wanted ->
        Enum.any?(wanted, fn
          "[Unset]" -> value in [nil, "", []]
          option -> value == option or (is_list(value) and option in value)
        end)
      end

      matches? = fn value, filter ->
        Enum.all?(filter, fn
          {"values", wanted} ->
            matches_values?.(value, wanted)

          {"text", wanted} ->
            is_binary(value) and String.contains?(String.downcase(value), String.downcase(wanted))

          {"date_min", min} ->
            value not in [nil, ""] and value >= min

          {"date_max", max} ->
            value not in [nil, ""] and value <= max
        end)
      end

      random_filter = fn
        id when id in [select, multi] ->
          %{"values" => some.(["[Unset]", "Missing" | options])}

        ^text ->
          Enum.random([
            %{
              "text" => Enum.random(["r", "RIV", "%", "_", "\\", "\"", "字", "bank", "nul", "zz"])
            },
            %{"values" => ["[Unset]"]}
          ])

        ^date ->
          %{"date_min" => Enum.random(dates), "date_max" => Enum.random(dates)}
          |> Map.take(some.(["date_min", "date_max"]))
      end

      for _ <- 1..300 do
        filters = [select, multi, text, date] |> some.() |> Map.new(&{&1, random_filter.(&1)})

        {query, _} =
          Material.MediaSearch.search_query(
            Material.MediaSearch.changeset(%{
              "project_id" => project.id,
              "project_attributes" => filters
            })
          )

        expected =
          for {id, values} <- media,
              Enum.all?(filters, fn {attr, filter} -> matches?.(values[attr], filter) end),
              do: id

        assert query |> Ecto.Query.select([m], m.id) |> Repo.all() |> Enum.sort() ==
                 Enum.sort(expected),
               "mismatch for #{inspect(filters)}"
      end
    end

    test "query_media/1 works with basic text search" do
      assert Enum.empty?(Material.query_media())

      Enum.map(1..25, fn _ -> media_fixture() end)
      Enum.map(1..25, fn _ -> media_fixture(%{attr_description: "this is foobar"}) end)

      changeset = Material.MediaSearch.changeset(%{query: "foobar"})
      {query, _} = Material.MediaSearch.search_query(changeset)

      assert length(Material.query_media()) == 50
      assert length(Material.query_media(query)) == 25
    end

    test "query_media/1 works with searching by slug" do
      assert Enum.empty?(Material.query_media())

      Enum.map(1..25, fn _ -> media_fixture() end)
      Enum.map(1..25, fn _ -> media_fixture(%{attr_description: "this is foobar"}) end)
      main = media_fixture()

      changeset = Material.MediaSearch.changeset(%{query: "#{main.slug}"})
      {query, _} = Material.MediaSearch.search_query(changeset)
      assert length(Material.query_media()) == 51
      assert length(Material.query_media(query)) == 1

      project = Platform.ProjectsFixtures.project_fixture(%{code: "HELLO"})

      {:ok, main} = Material.update_media(main, %{project_id: project.id})

      assert length(Material.query_media(query)) == 1

      changeset = Material.MediaSearch.changeset(%{query: "HELLO-#{main.slug}"})

      {query, _} = Material.MediaSearch.search_query(changeset)
      assert length(Material.query_media()) == 51
      assert length(Material.query_media(query)) == 1
    end

    test "query_media/1 works with longer text search" do
      assert Enum.empty?(Material.query_media())

      Enum.map(1..1000, fn _ ->
        media_fixture(%{attr_description: Faker.Lorem.Shakespeare.En.hamlet()})
      end)

      Enum.map(1..3, fn _ ->
        media_fixture(%{
          attr_description:
            (Faker.Lorem.Shakespeare.En.hamlet() |> String.slice(0..100)) <>
              " internet " <> (Faker.Lorem.Shakespeare.En.hamlet() |> String.slice(0..100))
        })
      end)

      changeset = Material.MediaSearch.changeset(%{query: "internet"})
      {query, _} = Material.MediaSearch.search_query(changeset)

      assert length(Material.query_media()) == 1003
      assert length(Material.query_media(query)) == 3
    end

    test "MediaSearch.filter_viewable/2 excludes hidden media" do
      user = user_fixture()
      admin = admin_user_fixture()

      project = project_fixture()

      Projects.create_project_membership(%{
        username: user.username,
        project_id: project.id,
        role: :viewer
      })

      Projects.create_project_membership(%{
        username: admin.username,
        project_id: project.id,
        role: :owner
      })

      Enum.map(1..50, fn _ ->
        media_fixture(%{project_id: project.id})
      end)

      Enum.map(1..10, fn _ ->
        media_fixture(%{project_id: project.id})
      end)
      |> Enum.map(
        &Material.update_media_attribute(&1, Material.Attribute.get_attribute(:restrictions), %{
          attr_restrictions: ["Hidden"]
        })
      )

      assert length(Material.query_media()) == 60
      assert length(Material.MediaSearch.filter_viewable(user) |> Material.query_media()) == 50
      assert length(Material.MediaSearch.filter_viewable(admin) |> Material.query_media()) == 60
    end

    test "MediaSearch.filter_viewable/2 and text search compose properly" do
      user = user_fixture()
      admin = admin_user_fixture()

      project = project_fixture()

      Projects.create_project_membership(%{
        username: user.username,
        project_id: project.id,
        role: :editor
      })

      Projects.create_project_membership(%{
        username: admin.username,
        project_id: project.id,
        role: :owner
      })

      Enum.map(1..50, fn _ ->
        media_fixture(%{attr_description: "description is foo bar!", project_id: project.id})
      end)

      Enum.map(1..50, fn _ ->
        media_fixture(%{attr_description: "description is bing bong!", project_id: project.id})
      end)

      (Enum.map(1..10, fn _ ->
         media_fixture(%{attr_description: "description is foo bar!", project_id: project.id})
       end) ++
         Enum.map(1..10, fn _ ->
           media_fixture(%{attr_description: "description is bing bong!", project_id: project.id})
         end))
      |> Enum.map(
        &Material.update_media_attribute(&1, Material.Attribute.get_attribute(:restrictions), %{
          attr_restrictions: ["Hidden"]
        })
      )

      assert length(Material.query_media()) == 120

      {query, _} =
        Material.MediaSearch.search_query(Material.MediaSearch.changeset(%{query: "bing bong"}))

      assert length(
               query
               |> Material.MediaSearch.filter_viewable(admin)
               |> Material.query_media()
             ) == 60

      assert length(query |> Material.MediaSearch.filter_viewable(user) |> Material.query_media()) ==
               50
    end

    test "query_media_paginated/0 paginates" do
      assert Enum.empty?(Material.query_media_paginated().entries)

      Enum.map(1..100, fn _ -> media_fixture() end)

      assert length(Material.query_media_paginated().entries) == 50
      assert length(Material.query_media_paginated(Material.Media, limit: 100).entries) == 100
    end

    test "values_of_attribute/1 gets all values of the attribute" do
      attr = Material.Attribute.get_attribute(:tags)
      assert Material.get_values_of_attribute(attr) == []

      {:ok, _} =
        Material.update_media_attribute(
          media_fixture(),
          Material.Attribute.get_attribute(:tags),
          %{
            attr_tags: ["tag 1", "tag 2"]
          }
        )

      {:ok, _} =
        Material.update_media_attribute(
          media_fixture(),
          Material.Attribute.get_attribute(:tags),
          %{
            attr_tags: ["tag 3"]
          }
        )

      real_vals = ["tag 1", "tag 2", "tag 3"]
      found_vals = Material.get_values_of_attribute(attr)

      assert length(real_vals) == length(real_vals)
      assert Enum.all?(real_vals, &Enum.member?(found_vals, &1))
    end
  end
end
