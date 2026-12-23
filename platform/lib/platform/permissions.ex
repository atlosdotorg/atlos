defmodule Platform.Permissions do
  @moduledoc """
  This module contains functions for checking permissions. This is intended as a central hub for all permission checks, so that we can easily change the logic in one place.
  """

  use Memoize

  alias Platform.Material
  alias Platform.Accounts
  alias Platform.Accounts.User
  alias Platform.Material.Media
  alias Platform.Material.MediaVersion
  alias Platform.Material.Attribute
  alias Platform.Updates.Update
  alias Platform.Projects
  alias Platform.Projects.Project
  alias Platform.Projects.ProjectMembership
  alias Platform.API.APIToken

  def can_view_project_members?(%User{} = user, %Project{} = project) do
    membership = Projects.get_project_membership_by_user_and_project(user, project)

    can_view_project?(
      user,
      project,
      membership
    ) and membership.role != :data_only_viewer
  end

  def can_view_project?(%User{} = user, %Project{} = project) do
    can_view_project?(
      user,
      project,
      Projects.get_project_membership_by_user_and_project(user, project)
    )
  end

  defp can_view_project?(%User{}, %Project{} = project, membership) do
    not is_nil(membership) and membership.project_id == project.id
  end

  def can_create_project?(%User{} = user) do
    case Platform.Security.get_security_mode_state() do
      :normal ->
        # Everyone can create a project
        case System.get_env("RESTRICT_PROJECT_CREATION") do
          "true" -> Accounts.is_privileged(user)
          _ -> not Accounts.is_muted(user)
        end

      _ ->
        Accounts.is_admin(user)
    end
  end

  def can_edit_project_metadata?(%User{} = user, %Project{id: nil}) do
    can_create_project?(user)
  end

  def can_edit_project_metadata?(%User{} = _, %Project{active: false}) do
    false
  end

  def can_edit_project_metadata?(%User{} = user, %Project{} = project) do
    case Projects.get_project_membership_by_user_and_project(user, project) do
      %Projects.ProjectMembership{role: :owner} -> true
      %Projects.ProjectMembership{role: :manager} -> true
      _ -> false
    end
  end

  def can_view_project_deleted_media?(%User{} = user, %Project{} = project) do
    case Projects.get_project_membership_by_user_and_project(user, project) do
      %Projects.ProjectMembership{role: :owner} -> true
      %Projects.ProjectMembership{role: :manager} -> true
      _ -> false
    end
  end

  def can_edit_project_members?(%User{} = user, %Project{} = project) do
    case Projects.get_project_membership_by_user_and_project(user, project) do
      %Projects.ProjectMembership{role: :owner} -> true
      _ -> false
    end
  end

  def can_edit_project_api_tokens?(%User{} = user, %Project{} = project) do
    case Projects.get_project_membership_by_user_and_project(user, project) do
      %Projects.ProjectMembership{role: :owner} ->
        not Platform.Billing.is_enabled?() or
          (Platform.Billing.is_enabled?() and Platform.Billing.get_user_plan(user).allowed_api)

      _ ->
        false
    end
  end

  # Not memoized: memoizing on the full %Media{} struct (with preloaded updates, versions, and
  # project attributes) made every call deep-normalize and copy a huge key into ETS. Everything
  # this function depends on is already cached by key (security state, is_project_active?/1).
  def _is_media_editable?(%Media{project_id: nil}), do: true

  def _is_media_editable?(%Media{} = media) do
    # Security mode must be normal, the media can't be deleted, and its project must be active.

    with :normal <- Platform.Security.get_security_mode_state(),
         false <- media.deleted,
         true <- Projects.is_project_active?(media.project_id) do
      true
    else
      _ -> false
    end
  end

  def can_api_token_read_updates?(%APIToken{} = token) do
    Enum.member?(token.permissions, :read) and token.is_active
  end

  def can_api_token_post_comment?(%APIToken{} = token, %Media{} = media) do
    Enum.member?(token.permissions, :comment) and token.is_active and
      token.project_id == media.project_id and _is_media_editable?(media)
  end

  def can_api_token_create_media?(%APIToken{} = token) do
    Enum.member?(token.permissions, :edit) and token.is_active
  end

  def can_api_token_edit_media?(%APIToken{} = token, %Media{} = media) do
    # If media is being created and doesn't yet have a project, the token should able to give the media a project
    Enum.member?(token.permissions, :edit) and token.is_active and
      _is_media_editable?(media) and
      (token.project_id == media.project_id or is_nil(media.project_id))
  end

  def can_api_token_update_attribute?(
        %APIToken{} = token,
        %Media{} = media,
        %Attribute{} = _attribute
      ) do
    can_api_token_edit_media?(token, media)
  end

  def can_change_project_active_status?(%User{} = user, %Project{} = project) do
    case Projects.get_project_membership_by_user_and_project(user, project) do
      %Projects.ProjectMembership{role: :owner} -> true
      _ -> false
    end
  end

  def can_add_media_to_project?(%User{}, %Project{active: false}) do
    false
  end

  def can_add_media_to_project?(%User{} = user, %Project{} = project) do
    case Projects.get_project_membership_by_user_and_project(user, project) do
      %Projects.ProjectMembership{role: :owner} -> true
      %Projects.ProjectMembership{role: :manager} -> true
      %Projects.ProjectMembership{role: :editor} -> true
      _ -> false
    end
  end

  def can_add_media_to_project?(%APIToken{} = token, %Project{} = project) do
    Enum.member?(token.permissions, :edit) and token.is_active and project.active
  end

  def can_bulk_upload_media_to_project?(%User{}, %Project{active: false}) do
    false
  end

  def can_bulk_upload_media_to_project?(%User{} = user, %Project{} = project) do
    case Projects.get_project_membership_by_user_and_project(user, project) do
      %Projects.ProjectMembership{role: :owner} -> true
      %Projects.ProjectMembership{role: :manager} -> true
      _ -> false
    end
  end

  def can_delete_media?(%User{} = user, %Media{} = media) do
    # This is a soft delete
    Projects.is_project_active?(media.project_id) and
      case Projects.get_project_membership_by_user_and_project_id(user, media.project_id) do
        %Projects.ProjectMembership{role: :owner} -> true
        %Projects.ProjectMembership{role: :manager} -> true
        _ -> false
      end
  end

  def can_view_media?(%User{}, %Media{project_id: nil}) do
    true
  end

  def can_view_media?(%User{} = user, %Media{} = media) do
    membership = Projects.get_project_membership_by_user_and_project_id(user, media.project_id)

    can_view_media?(user, media, membership)
  end

  defp can_view_media?(%User{}, %Media{}, nil) do
    # The user is not a member of the project, so they can't view the media.
    false
  end

  defp can_view_media?(
         %User{} = user,
         %Media{} = media,
         %ProjectMembership{} = project_membership
       ) do
    media =
      case media.project do
        %Project{} -> media
        _ -> Platform.Repo.preload(media, :project)
      end

    if project_membership.project_id != media.project_id do
      raise "Project membership and media project ID do not match"
    end

    case can_view_project?(user, media.project, project_membership) do
      true ->
        case {media.attr_restrictions, media.deleted} do
          {nil, false} ->
            true

          {_, true} ->
            project_membership.role == :owner or project_membership.role == :manager

          {values, false} ->
            # Restrictions are present.
            if Enum.member?(values, "Hidden") do
              project_membership.role == :owner or project_membership.role == :manager
            else
              true
            end
        end

      false ->
        # The user can't view the project, so they can't view the media.
        false
    end
  end

  def can_view_attribute?(%User{} = user, %Media{} = media, %Attribute{} = attribute) do
    membership = Projects.get_project_membership_by_user_and_project_id(user, media.project_id)

    can_view_attribute?(user, media, attribute, membership)
  end

  def can_view_attribute?(
        %User{} = user,
        %Media{} = media,
        %Attribute{} = attribute,
        %ProjectMembership{} = project_membership
      ) do
    # We don't want data-only viewers to see multi-users fields, because that
    # would reveal members of the project.
    can_view_media?(user, media, project_membership) and
      (project_membership.role != :data_only_viewer or attribute.type != :multi_users)
  end

  @doc """
  Equivalent to `can_view_media?`, but takes a list of media instead of a single
  media. Helpful for filtering lists of media and avoiding n+1 queries.

  Unlike most other functions in this module, this function takes the list of
  media as the first argument so that it can more easily be used in pipes.
  """
  def filter_to_viewable_media(media_list, %User{} = user) when is_list(media_list) do
    user_memberships =
      Projects.get_users_project_memberships_without_attributes(user)
      |> Enum.into(%{}, fn membership -> {membership.project_id, membership} end)

    media_list |> Enum.filter(&can_view_media?(user, &1, user_memberships[&1.project_id]))
  end

  def has_hit_edit_limit(%User{} = user) do
    if not Platform.Billing.is_enabled?() do
      false
    else
      _has_hit_edit_limit(user.id)
    end
  end

  # Keyed on the user ID rather than the (potentially large) user struct.
  defmemo _has_hit_edit_limit(user_id), expires_in: 1000 do
    Platform.Billing.has_user_exceeded_edit_limit?(Platform.Accounts.get_user!(user_id))
  end

  def can_edit_media?(%User{} = user, %Media{} = media) do
    # This includes uploading new media versions as well as editing attributes.
    membership = Projects.get_project_membership_by_user_and_project_id(user, media.project_id)

    with true <- _is_media_editable?(media),
         false <- has_hit_edit_limit(user),
         true <- can_view_media?(user, media),
         true <- not is_nil(membership) or is_nil(media.project_id),
         false <- Enum.member?(user.restrictions || [], :muted),
         true <-
           is_nil(media.slug) or is_nil(media.project) or
             membership.role == :owner or membership.role == :manager or
             (membership.role == :editor and
                not (Enum.member?(media.attr_restrictions || [], "Frozen") ||
                       media.attr_status == "Completed" || media.attr_status == "Cancelled")) do
      true
    else
      _ -> false
    end
  end

  def can_edit_media?(%APIToken{} = token, %Media{} = media) do
    can_api_token_edit_media?(token, media)
  end

  def can_edit_media?(%User{} = user, %Media{} = media, %Attribute{} = attribute) do
    # This includes uploading new media versions as well as editing attributes.
    membership = Projects.get_project_membership_by_user_and_project_id(user, media.project_id)

    with false <- is_nil(membership),
         true <- can_edit_media?(user, media) do
      if attribute.is_restricted do
        membership.role == :owner or membership.role == :manager
      else
        true
      end
    else
      _ -> false
    end
  end

  def can_set_restricted_attribute_values?(
        %User{} = user,
        %Media{} = media,
        %Attribute{} = _attribute
      ) do
    membership = Projects.get_project_membership_by_user_and_project_id(user, media.project_id)

    with false <- is_nil(membership),
         true <- can_edit_media?(user, media) do
      membership.role == :owner or membership.role == :manager
    else
      _ -> false
    end
  end

  def can_set_restricted_attribute_values_within_project?(
        %User{} = user,
        %Project{} = project,
        %Attribute{} = _attribute
      ) do
    # Distinct from can_set_restricted_attribute_values? because we also need to
    # check when the media does not yet exist (e.g., when creating a new
    # incident).

    membership = Projects.get_project_membership_by_user_and_project_id(user, project.id)

    with false <- is_nil(membership) do
      membership.role == :owner or membership.role == :manager
    else
      _ -> false
    end
  end

  def can_comment_on_media?(%User{} = user, %Media{} = media) do
    if Accounts.is_auto_account(user) do
      true
    else
      membership = Projects.get_project_membership_by_user_and_project_id(user, media.project_id)

      with true <- _is_media_editable?(media),
           true <- can_view_media?(user, media),
           false <- is_nil(membership),
           true <-
             (is_nil(media.attr_restrictions) or Enum.empty?(media.attr_restrictions)) or
               (not is_nil(media.project) and
                  (Enum.member?(media.attr_restrictions, "Hidden") or
                     Enum.member?(media.attr_restrictions, "Frozen")) and
                  (membership.role == :owner or membership.role == :manager)) do
        true
      else
        _ -> false
      end
    end
  end

  def can_merge_media?(%User{} = user, %Media{} = media) do
    membership = Projects.get_project_membership_by_user_and_project_id(user, media.project_id)

    with false <- is_nil(membership),
         true <- can_edit_media?(user, media) do
      membership.role == :owner or membership.role == :manager
    else
      _ -> false
    end
  end

  def can_copy_media?(%User{} = user, %Media{} = media) do
    membership = Projects.get_project_membership_by_user_and_project_id(user, media.project_id)

    with false <- is_nil(membership),
         true <- can_edit_media?(user, media) do
      membership.role == :owner or membership.role == :manager
    else
      _ -> false
    end
  end

  def can_create_media?(%User{} = user) do
    # Separate from `can_add_media_to_project?` because this is for creating media that is not yet associated with a project.
    not Enum.member?(user.restrictions || [], :muted)
  end

  # Prefer the media already preloaded on the update/version, but only if it's the right one and its
  # (current) project is loaded too, since the permission checks depend on both. Otherwise, fall back
  # to a (lightweight, project-only) lookup. Permission checks never need versions/updates.
  defp _get_media_for(%{
         media_id: id,
         media: %Media{id: id, project_id: project_id, project: %Project{id: project_id}} = media
       }),
       do: media

  defp _get_media_for(%{media_id: media_id}), do: _get_media_from_id(media_id)

  defmemo _get_media_from_id(media_id), expires_in: 1000 do
    Platform.Repo.get!(Media, media_id) |> Platform.Repo.preload(:project)
  end

  def can_view_update?(%User{} = user, %Update{} = update) do
    media = _get_media_for(update)
    membership = Projects.get_project_membership_by_user_and_project_id(user, media.project_id)

    can_view_update?(user, %{update | media: media}, membership)
  end

  defp can_view_update?(%User{}, %Update{}, nil) do
    # The user is not a member of the project, so they can't view the update.
    false
  end

  defp can_view_update?(
         %User{} = user,
         %Update{media: %Media{}} = update,
         %ProjectMembership{} = membership
       ) do
    with true <- can_view_media?(user, update.media, membership) do
      case update.hidden do
        true -> membership.role == :owner or membership.role == :manager
        false -> membership.role != :data_only_viewer
      end
    else
      _ -> false
    end
  end

  def filter_to_viewable_updates(update_list, %User{} = user) when is_list(update_list) do
    user_memberships =
      Projects.get_users_project_memberships_without_attributes(user)
      |> Enum.into(%{}, fn membership -> {membership.project_id, membership} end)

    updates_with_media = Platform.Repo.preload(update_list, :media)

    updates_with_media
    |> Enum.filter(&can_view_update?(user, &1, user_memberships[&1.media.project_id]))
  end

  def can_view_media_version?(%User{} = user, %MediaVersion{} = version) do
    media = _get_media_for(version)

    with true <- can_view_media?(user, media),
         membership when not is_nil(membership) <-
           Projects.get_project_membership_by_user_and_project(user, media.project) do
      case version.visibility == :removed do
        true -> membership.role == :owner or membership.role == :manager
        false -> true
      end
    else
      _ -> false
    end
  end

  def can_change_media_version_visibility?(%User{} = user, %MediaVersion{} = version) do
    media = _get_media_for(version)

    with true <- can_view_media?(user, media),
         membership when not is_nil(membership) <-
           Projects.get_project_membership_by_user_and_project(user, media.project) do
      membership.role == :owner or membership.role == :manager
    else
      _ -> false
    end
  end

  def can_rearchive_media_version?(%User{} = user, %MediaVersion{} = version) do
    # Its status is :error, and they're not a data-only viewer
    version.status == :error and
      version.upload_type == :direct and
      (
        media = _get_media_for(version)

        with true <- can_view_media?(user, media),
             true <- media.project.active,
             membership when not is_nil(membership) <-
               Projects.get_project_membership_by_user_and_project(user, media.project) do
          case version.visibility == :removed do
            true -> membership.role == :owner or membership.role == :manager
            false -> membership.role != :data_only_viewer
          end
        else
          _ -> false
        end
      )
  end

  def can_user_change_update_visibility?(%User{} = user, %Update{} = update) do
    media = _get_media_for(update)

    with true <- can_view_media?(user, media),
         membership when not is_nil(membership) <-
           Projects.get_project_membership_by_user_and_project(user, media.project) do
      membership.role == :owner or membership.role == :manager
    else
      _ -> false
    end
  end

  def can_export_full?(%User{} = user, %Project{} = project) do
    case Projects.get_project_membership_by_user_and_project(user, project) do
      %Projects.ProjectMembership{role: :owner} -> true
      %Projects.ProjectMembership{role: :manager} -> true
      _ -> false
    end
  end

  def can_create_invite?(%User{} = _) do
    true
  end
end
