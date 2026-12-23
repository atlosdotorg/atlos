defmodule Platform.UpdatesTest do
  use Platform.DataCase, async: true

  alias Platform.Material
  alias Platform.Updates
  alias Platform.Permissions
  alias Platform.Projects
  alias Platform.Repo

  import Platform.MaterialFixtures
  import Platform.AccountsFixtures
  import Platform.ProjectsFixtures

  describe "updates" do
    test "Material.update_media_attribute_audited creates an update" do
      admin = admin_user_fixture()
      media = media_fixture(%{project_id: project_fixture(%{}, owner: admin).id})

      assert Enum.empty?(Updates.get_updates_for_media(media))

      assert {:ok, _} =
               Material.update_media_attribute_audited(
                 media,
                 Material.Attribute.get_attribute(:restrictions),
                 admin,
                 %{
                   "explanation" => "Very important explanation",
                   "attr_restrictions" => ["Frozen"]
                 }
               )

      updates = Updates.get_updates_for_media(media)
      assert length(updates) == 1

      assert hd(updates).user_id == admin.id
      assert hd(updates).media_id == media.id
      assert hd(updates).hidden == false
    end

    test "the recently updated media feed only includes updates by the user it's restricted to" do
      owner = user_fixture()
      editor = user_fixture()
      project = project_fixture(%{}, owner: owner)
      media = media_fixture(%{project_id: project.id}, for_user: editor)

      for {user, comment} <- [{owner, "by owner"}, {editor, "by editor"}] do
        assert {:ok, _} =
                 Updates.change_from_comment(media, user, %{"explanation" => comment})
                 |> Updates.create_update_from_changeset()
      end

      comments = fn opts ->
        [media] = Material.get_recently_updated_media_paginated([for_user: owner] ++ opts)
        media.updates |> Enum.map(& &1.explanation) |> Enum.sort()
      end

      assert comments.([]) == ["by editor", "by owner"]
      assert comments.(restrict_to_user: owner) == ["by owner"]
      assert comments.(restrict_to_user: editor) == ["by editor"]
    end

    test "an incident with several unread notifications appears once in the recently updated feed" do
      user = user_fixture()
      project = project_fixture(%{}, owner: user)
      [older, newer] = for _ <- 1..2, do: media_fixture(%{project_id: project.id})

      for {media, at} <- [{older, ~N[2024-01-01 00:00:00]}, {newer, ~N[2024-01-02 00:00:00]}],
          i <- 1..3 do
        {:ok, update} =
          Updates.change_from_comment(media, user, %{"explanation" => "comment #{i}"})
          |> Updates.create_update_from_changeset()

        update |> Ecto.Changeset.change(inserted_at: at) |> Repo.update!()

        Repo.insert!(%Platform.Notifications.Notification{
          user_id: user.id,
          media_id: media.id,
          update_id: update.id,
          type: :update
        })
      end

      feed = Material.get_recently_updated_media_paginated(for_user: user, limit: 2)

      assert Enum.map(feed, & &1.id) == [newer.id, older.id]
      assert Enum.all?(feed, & &1.has_unread_notification)
    end

    test "updates link to their media without duplicating its other associations" do
      user = user_fixture()
      media = media_fixture(%{project_id: project_fixture(%{}, owner: user).id})

      comment = fn i ->
        {:ok, _} =
          Updates.change_from_comment(media, user, %{"explanation" => "comment #{i}"})
          |> Updates.create_update_from_changeset()
      end

      # The size once copied to another process, which duplicates shared terms
      copied_size = fn -> media.id |> Material.get_media!() |> :erts_debug.flat_size() end

      Enum.each(1..20, comment)
      size_20 = copied_size.()
      Enum.each(21..40, comment)
      size_40 = copied_size.()

      # Linear growth at most doubles the size; quadratic growth would nearly quadruple it.
      assert size_40 < 2.2 * size_20

      loaded = Material.get_media!(media.id)
      assert length(loaded.updates) == 40

      for update <- loaded.updates do
        assert update.media.id == media.id
        assert update.media.project.id == loaded.project.id
        refute Ecto.assoc_loaded?(update.media.updates)
        refute Ecto.assoc_loaded?(update.media.versions)
        assert Permissions.can_view_update?(user, update)
      end
    end

    test "change_update_visibility/2 changes visibility" do
      admin = admin_user_fixture()
      media = media_fixture(%{project_id: project_fixture(%{}, owner: admin).id})

      assert Enum.empty?(Updates.get_updates_for_media(media))

      assert {:ok, _} =
               Material.update_media_attribute_audited(
                 media,
                 Material.Attribute.get_attribute(:restrictions),
                 admin,
                 %{
                   "explanation" => "Very important explanation",
                   "attr_restrictions" => ["Frozen"]
                 }
               )

      assert {:ok, _} =
               Updates.change_from_comment(media, admin, %{
                 "explanation" => "This is my comment."
               })
               |> Updates.create_update_from_changeset()

      updates = Updates.get_updates_for_media(media)

      assert length(updates) == 2

      assert {:ok, _} =
               Updates.change_update_visibility(hd(updates), true)
               |> Updates.update_update_from_changeset()

      modified_updates = Updates.get_updates_for_media(media)
      assert length(modified_updates) == 2
      assert Enum.any?(Enum.map(modified_updates, & &1.hidden))
    end

    test "Permissions.can_view_update?/2 works for admins" do
      admin = admin_user_fixture()
      media = media_fixture(%{project_id: project_fixture(%{}, owner: admin).id})
      user = user_fixture()

      {:ok, _} =
        Projects.create_project_membership(%{
          username: user.username,
          project_id: media.project_id,
          role: :editor
        })

      assert {:ok, _} =
               Material.update_media_attribute_audited(
                 media,
                 Material.Attribute.get_attribute(:restrictions),
                 admin,
                 %{
                   "explanation" => "Very important explanation",
                   "attr_restrictions" => ["Frozen"]
                 }
               )

      updates = Updates.get_updates_for_media(media)
      assert length(updates) == 1

      assert length(Enum.filter(updates, &Permissions.can_view_update?(user, &1))) == 1
      assert length(Enum.filter(updates, &Permissions.can_view_update?(admin, &1))) == 1

      assert {:ok, _} =
               Updates.change_update_visibility(hd(updates), true)
               |> Updates.update_update_from_changeset()

      modified_updates = Updates.get_updates_for_media(media)
      assert length(modified_updates) == 1
      assert Enum.any?(Enum.map(modified_updates, & &1.hidden))

      assert Enum.empty?(Enum.filter(modified_updates, &Permissions.can_view_update?(user, &1)))
      assert length(Enum.filter(modified_updates, &Permissions.can_view_update?(admin, &1))) == 1

      # Quick check to also verify get_updates_for_media excludes hidden
      assert Enum.empty?(Updates.get_updates_for_media(media, true))
    end
  end
end
