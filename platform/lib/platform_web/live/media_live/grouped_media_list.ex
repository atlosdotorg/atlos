defmodule PlatformWeb.MediaLive.GroupedMediaList do
  use PlatformWeb, :live_component
  import Ecto.Query, only: [limit: 2, order_by: 2]
  alias Platform.Material

  def groups(%Platform.Accounts.User{} = _user) do
    [
      {"To Do", %{"attr_status" => ["To Do"]}},
      {"In Progress", %{"attr_status" => ["In Progress"]}},
      {"Help Needed", %{"attr_status" => ["Help Needed"]}},
      {"Ready for Review", %{"attr_status" => ["Ready for Review"]}}
    ]
  end

  def update(assigns, socket) do
    user = assigns.current_user

    groups =
      Enum.map(groups(user), fn {label, params} ->
        combined_params = Map.merge(assigns.params, params)
        {label, combined_params, list_media_ids(combined_params, user)}
      end)

    # Load the contents of all groups at once, instead of each group's separately
    media =
      groups
      |> Enum.flat_map(fn {_, _, ids} -> ids end)
      |> Material.stream_media_by_ids(for_user: user, preload_updates: false)
      |> Map.new(&{&1.id, &1})

    {:ok,
     socket
     |> assign(assigns)
     |> assign(
       :groups,
       Enum.map(groups, fn {label, params, ids} ->
         {label, params, for(id <- ids, item = media[id], do: item)}
       end)
     )}
  end

  defp list_media_ids(params, user) do
    {query, opts} =
      params |> Material.MediaSearch.changeset() |> Material.MediaSearch.search_query()

    query
    |> Material.MediaSearch.filter_viewable(user)
    # Fallback for equal values
    |> order_by(desc: :id)
    |> limit(4)
    |> Material.query_media_and_project_ids(Keyword.put(opts, :for_user, user))
    |> Enum.map(&elem(&1, 0))
  end

  def render(assigns) do
    ~H"""
    <section class="flex flex-col mx-auto gap-16 mb-16 w-full">
      <%= for {label, params, media} <- @groups do %>
        <% link = Routes.live_path(@socket, PlatformWeb.MediaLive.Index, params) %>
        <div>
          <div>
            <div class="mb-4 md:flex md:justify-between md:items-center">
              <.link
                navigate={link}
                class={"block text-2xl font-medium heading " <> Platform.Material.Attribute.attr_color(:status, label)}
              >
                <%= label %>
              </.link>
              <.link
                class="block sm:mt-0 font-medium text-neutral-600 hover:text-neutral-800"
                navigate={link}
              >
                All
                <span class={"badge text-sm mb-px " <> Platform.Material.Attribute.attr_color(:status, label)}>
                  <%= label %>
                </span>
                incidents &rarr;
              </.link>
            </div>
            <%= if Enum.empty?(media) do %>
              <div class="text-center py-12 rounded border-neutral-300 w-full border border-dashed w-full border-2">
                <svg
                  class="mx-auto h-16 w-16 text-gray-400"
                  fill="none"
                  viewBox="0 0 24 24"
                  stroke="currentColor"
                  aria-hidden="true"
                >
                  <path
                    vector-effect="non-scaling-stroke"
                    stroke-linecap="round"
                    stroke-linejoin="round"
                    stroke-width="2"
                    d="M9 13h6m-3-3v6m-9 1V7a2 2 0 012-2h6l2 2h6a2 2 0 012 2v8a2 2 0 01-2 2H5a2 2 0 01-2-2z"
                  />
                </svg>
                <h3 class="mt-2 font-medium text-gray-900">No incidents</h3>
              </div>
            <% else %>
              <div class="grid gap-4 grid-cols-1 sm:grid-cols-2 xl:grid-cols-4 sm:grid-rows-1">
                <%= for m <- media do %>
                  <.media_card media={m} current_user={@current_user} />
                <% end %>
              </div>
              <div class="my-2 text-sm"></div>
            <% end %>
          </div>
        </div>
      <% end %>
    </section>
    """
  end
end
