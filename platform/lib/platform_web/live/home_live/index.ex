defmodule PlatformWeb.HomeLive.Index do
  use PlatformWeb, :live_view
  alias Platform.Material
  alias Platform.Permissions

  def mount(_params, _session, socket) do
    {
      :ok,
      socket
      |> assign(:title, "Home"),
      # Only needed to render the page once, so there's no need to keep these in memory
      temporary_assigns: [overview_media: [], projects: []]
    }
  end

  def handle_params(_params, _uri, socket) do
    {:noreply,
     socket
     |> assign(:projects, Platform.Projects.list_projects_for_user(socket.assigns.current_user))
     |> assign(
       :status_statistics,
       Material.status_overview_statistics(
         for_user: socket.assigns.current_user,
         exclude_archived_projects: true
       )
     )
     |> assign(
       :user_updates_last_30d,
       Platform.Updates.get_total_updates_by_user_over_30d(socket.assigns.current_user)
     )
     |> assign(:overview_media, get_overview_media(socket))
     |> assign(:full_width, true)
     |> assign(:search_changeset, Material.MediaSearch.changeset())}
  end

  # The number of incidents in the "Quick Access" section
  @overview_size 4

  defp get_overview_media(socket) do
    user = socket.assigns.current_user

    recent =
      [
        # Recently modified by the user
        [restrict_to_user: user],
        # Recently modified, with an unread notification
        [limit_to_unread_notifications: true],
        # Recently modified by the user, and subscribed to
        [restrict_to_user: user, limit_to_subscriptions: true],
        # Recently modified by the user, and assigned to them
        [restrict_to_user: user, limit_to_assignments: true]
      ]
      |> Enum.flat_map(
        &Material.list_recently_updated_media_ids([for_user: user, limit: @overview_size] ++ &1)
      )
      |> Enum.sort_by(fn {_id, last_update_time} -> last_update_time end, {:desc, NaiveDateTime})
      |> Enum.uniq_by(fn {id, _last_update_time} -> id end)
      |> Enum.take(@overview_size)
      |> Material.get_recently_updated_media_by_ids(for_user: user, preload_updates: false)
      |> Permissions.filter_to_viewable_media(user)

    if length(recent) < @overview_size do
      # Backfill with the newest incidents
      newest =
        Material.query_media_paginated(Material.Media,
          for_user: user,
          limit: @overview_size,
          preload_updates: false
        ).entries
        |> Permissions.filter_to_viewable_media(user)

      (recent ++ newest) |> Enum.uniq_by(& &1.id) |> Enum.take(@overview_size)
    else
      recent
    end
  end

  def handle_event("validate", params, socket) do
    # For the search bar
    handle_event("save", params, socket)
  end

  def handle_event("save", %{"search" => params}, socket) do
    # For the search bar
    {:noreply,
     socket
     |> push_navigate(
       to:
         Routes.live_path(
           socket,
           PlatformWeb.MediaLive.Index,
           params
         )
     )}
  end
end
