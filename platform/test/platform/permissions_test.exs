defmodule Platform.PermissionsTest do
  use Platform.DataCase, async: true

  alias Platform.Projects
  alias Platform.Permissions
  alias Platform.ProjectsFixtures
  alias Platform.AccountsFixtures
  alias Platform.MaterialFixtures

  setup do
    project = ProjectsFixtures.project_fixture()
    user = AccountsFixtures.user_fixture()
    owner = AccountsFixtures.user_fixture()
    manager = AccountsFixtures.user_fixture()
    editor = AccountsFixtures.user_fixture()

    Projects.create_project_membership(%{
      project_id: project.id,
      username: owner.username,
      role: :owner
    })

    Projects.create_project_membership(%{
      project_id: project.id,
      username: manager.username,
      role: :manager
    })

    Projects.create_project_membership(%{
      project_id: project.id,
      username: editor.username,
      role: :editor
    })

    media = MaterialFixtures.media_fixture(%{project_id: project.id})

    {:ok,
     project: project, user: user, owner: owner, manager: manager, editor: editor, media: media}
  end

  describe "permissions" do
    test "can_view_project?/2", context do
      assert Permissions.can_view_project?(context.owner, context.project)
      refute Permissions.can_view_project?(context.user, context.project)
    end

    test "can_create_project?/1", context do
      assert Permissions.can_create_project?(context.user)
    end

    test "can_edit_project_metadata?/2", context do
      assert Permissions.can_edit_project_metadata?(context.owner, context.project)
      refute Permissions.can_edit_project_metadata?(context.editor, context.project)
    end

    test "can_view_project_deleted_media?/2", context do
      assert Permissions.can_view_project_deleted_media?(context.manager, context.project)
      refute Permissions.can_view_project_deleted_media?(context.editor, context.project)
    end

    test "can_edit_project_members?/2", context do
      assert Permissions.can_edit_project_members?(context.owner, context.project)
      refute Permissions.can_edit_project_members?(context.manager, context.project)
    end

    test "can_change_project_active_status?/2", context do
      assert Permissions.can_change_project_active_status?(context.owner, context.project)
      refute Permissions.can_change_project_active_status?(context.manager, context.project)
    end

    test "can_add_media_to_project?/2", context do
      assert Permissions.can_add_media_to_project?(context.editor, context.project)
      refute Permissions.can_add_media_to_project?(context.user, context.project)
    end

    test "can_delete_media?/2", context do
      assert Permissions.can_delete_media?(context.manager, context.media)
      refute Permissions.can_delete_media?(context.editor, context.media)
    end

    test "can_view_media?/2", context do
      assert Permissions.can_view_media?(context.owner, context.media)
      refute Permissions.can_view_media?(context.user, context.media)
    end

    test "can_edit_media?/2", context do
      assert Permissions.can_edit_media?(context.editor, context.media)
      refute Permissions.can_edit_media?(context.user, context.media)
    end

    test "can_comment_on_media?/2", context do
      assert Permissions.can_comment_on_media?(context.editor, context.media)
      refute Permissions.can_comment_on_media?(context.user, context.media)
    end

    test "can_merge_media?/2", context do
      assert Permissions.can_merge_media?(context.owner, context.media)
      refute Permissions.can_merge_media?(context.editor, context.media)
    end

    test "can_create_media?/1", context do
      assert Permissions.can_create_media?(context.editor)
    end

    test "media version checks don't depend on how the media was preloaded", context do
      {:ok, version} =
        Platform.Material.create_media_version(context.media, %{
          upload_type: :direct,
          status: :error,
          source_url: "https://example.com"
        })

      media_without_project = Platform.Repo.get!(Platform.Material.Media, context.media.id)

      # The media moved to this project, but its preloaded project is still the old one.
      stale_media = %{
        context.media
        | project: ProjectsFixtures.project_fixture(%{}, owner: context.user)
      }

      for media <- [
            context.media,
            media_without_project,
            stale_media,
            MaterialFixtures.media_fixture(%{}, for_user: context.user),
            version.media
          ] do
        version = %{version | media: media}

        assert Permissions.can_change_media_version_visibility?(context.owner, version)
        assert Permissions.can_change_media_version_visibility?(context.manager, version)
        refute Permissions.can_change_media_version_visibility?(context.editor, version)
        refute Permissions.can_change_media_version_visibility?(context.user, version)

        assert Permissions.can_rearchive_media_version?(context.owner, version)
        assert Permissions.can_rearchive_media_version?(context.editor, version)
        refute Permissions.can_rearchive_media_version?(context.user, version)

        assert Permissions.can_view_media_version?(context.editor, version)
        refute Permissions.can_view_media_version?(context.user, version)

        removed = %{version | visibility: :removed}
        assert Permissions.can_view_media_version?(context.owner, removed)
        refute Permissions.can_view_media_version?(context.editor, removed)
      end
    end

    test "update checks don't depend on how the media was preloaded", context do
      {:ok, update} =
        Platform.Updates.change_from_comment(context.media, context.editor, %{
          "explanation" => "This is my comment."
        })
        |> Platform.Updates.create_update_from_changeset()

      for media <- [
            context.media,
            Platform.Repo.get!(Platform.Material.Media, context.media.id),
            update.media
          ] do
        update = %{update | media: media}

        assert Permissions.can_view_update?(context.editor, update)
        refute Permissions.can_view_update?(context.user, update)
        assert Permissions.can_user_change_update_visibility?(context.owner, update)
        refute Permissions.can_user_change_update_visibility?(context.editor, update)
      end
    end
  end
end
