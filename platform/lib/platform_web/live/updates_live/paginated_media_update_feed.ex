defmodule PlatformWeb.UpdatesLive.PaginatedMediaUpdateFeed do
  use PlatformWeb, :live_component
  alias Platform.Material
  alias Platform.Permissions

  # More incidents are loaded as the user scrolls
  @page_size 10

  def update(assigns, socket) do
    socket =
      socket
      |> assign(assigns)
      |> assign(:additional_results_available, true)
      |> assign_new(:restrict_to_user, fn -> nil end)
      |> assign_new(:restrict_to_project_id, fn -> nil end)

    # If the user has scrolled already, reload everything they've loaded, rather than start over
    pagination_index = Map.get(socket.assigns, :pagination_index, 0)
    media = get_feed_media(socket, limit: @page_size * (pagination_index + 1))

    {:ok,
     socket
     |> assign(:pagination_index, pagination_index)
     |> assign(:seen_ids, MapSet.new())
     |> stream_media(media, reset: true)}
  end

  # We don't need the incidents once they've been rendered, so we stream them rather than keep them in
  # memory for as long as the page is open.
  defp stream_media(socket, media, opts \\ []) do
    new = Enum.reject(media, &MapSet.member?(socket.assigns.seen_ids, &1.id))

    socket
    |> assign(:seen_ids, MapSet.union(socket.assigns.seen_ids, MapSet.new(new, & &1.id)))
    |> stream(:media, Enum.reject(new, &Enum.empty?(&1.updates)), opts)
  end

  defp get_feed_media(socket, opts) do
    user = socket.assigns.current_user

    media =
      Material.get_recently_updated_media_paginated(
        Keyword.merge(opts,
          for_user: user,
          restrict_to_user: socket.assigns.restrict_to_user,
          restrict_to_project_id: socket.assigns.restrict_to_project_id,
          preload_updates: false
        )
      )
      |> Permissions.filter_to_viewable_media(user)

    updates =
      Platform.Updates.get_latest_viewable_updates(media, user, 3,
        restrict_to_user: socket.assigns.restrict_to_user
      )

    Enum.map(media, fn m -> %{m | updates: updates |> Map.get(m.id, []) |> Enum.reverse()} end)
  end

  def handle_event("load_more", _params, socket, depth \\ 10) do
    offset = @page_size * (socket.assigns.pagination_index + 1)
    results = get_feed_media(socket, offset: offset, limit: @page_size)

    new_socket =
      socket
      |> assign(:pagination_index, socket.assigns.pagination_index + 1)
      |> stream_media(results)
      |> assign(
        :additional_results_available,
        not Enum.empty?(results) or socket.assigns.pagination_index > 10
      )

    # Automatically recurse up to 10 times to try to get more results
    if MapSet.size(new_socket.assigns.seen_ids) == MapSet.size(socket.assigns.seen_ids) do
      if depth > 0 do
        handle_event("load_more", %{}, new_socket, depth - 1)
      else
        {:noreply, new_socket}
      end
    else
      {:noreply, new_socket}
    end
  end

  def render(assigns) do
    ~H"""
    <div class="flex flex-col gap-8 max-w-full">
      <%= if Enum.empty?(@seen_ids) do %>
        <div class="text-center mt-8">
          <Heroicons.archive_box class="mx-auto h-12 w-12 text-gray-400" />
          <h3 class="mt-2 text-sm font-medium text-gray-900">No activity to display</h3>
          <p class="mt-1 text-sm text-gray-500">Get started by working on an incident</p>
        </div>
      <% end %>
      <div
        id={"#{@id}-incidents"}
        phx-update="stream"
        class="flex flex-col gap-8 max-w-full empty:hidden"
      >
        <div
          :for={{dom_id, incident} <- @streams.media}
          id={dom_id}
          class="w-full max-w-full group"
          x-data
        >
          <.media_line_preview media={incident} />
          <ul class="rounded-lg p-4 bg-white shadow mt-2">
            <% len = min(3, length(incident.updates)) %>
            <%= for {update, idx} <- incident.updates |> Enum.with_index() do %>
              <.update_entry
                update={update}
                show_line={idx != len - 1}
                show_media={false}
                profile_ring={true}
                left_indicator={:profile}
                current_user={@current_user}
              />
            <% end %>
          </ul>
          <.link
            navigate={"/incidents/#{incident.slug}#comment-box"}
            class="text-xs text-neutral-500 mt-2 transition-all hover:text-urge-600 font-medium opacity-0 group-hover:opacity-100 group-focus-within:opacity-100"
          >
            <span x-ref="link">Open incident &rarr;</span>
          </.link>
        </div>
      </div>
      <div class="mx-auto mt-4 mb-8 text-center text-xs">
        <%= if not Enum.empty?(@seen_ids) and @additional_results_available do %>
          <button
            id="feed-load-more"
            phx-click="load_more"
            phx-target={@myself}
            phx-hook="LoadMoreOnScroll"
            data-list={"#{@id}-incidents"}
            class="text-button"
            phx-disable-with="Loading..."
          >
            Load More
          </button>
        <% end %>
      </div>
    </div>
    """
  end
end
