defmodule PlatformWeb.MediaLive.SubscribeButton do
  use PlatformWeb, :live_component
  alias Platform.Accounts
  alias Platform.Material

  # Lists can render dozens of these buttons at once, so we load the data for all of them together
  def update_many([{%{current_user: %Accounts.User{} = user}, _} | _] = assigns_sockets) do
    media_ids = Enum.map(assigns_sockets, fn {%{media: %Material.Media{id: id}}, _} -> id end)

    subscriptions = Material.get_subscriptions(media_ids, user)
    counts = Material.count_subscriptions(media_ids)

    Enum.map(assigns_sockets, fn {%{media: media} = assigns, socket} ->
      socket
      |> assign(assigns)
      |> assign(:subscription, subscriptions[media.id])
      |> assign(:count, Map.get(counts, media.id, 0))
      |> assign_new(:subscribed_label, fn -> "Subscribed" end)
      |> assign_new(:not_subscribed_label, fn -> "Subscribe" end)
      |> assign_new(:show_icon, fn -> true end)
      |> assign_new(:js_on_subscribe, fn -> "" end)
      |> assign_new(:js_on_unsubscribe, fn -> "" end)
      |> assign_new(:subscribed_classes, fn -> "" end)
      |> assign_new(:not_subscribed_classes, fn -> "" end)
    end)
  end

  def handle_event("subscribe", _input, socket) do
    case Material.subscribe_user(socket.assigns.media, socket.assigns.current_user) do
      {:ok, subscription} ->
        {:noreply,
         socket
         |> assign(:subscription, subscription)}

      {:error, _} ->
        # TODO: throw some kind of error?
        {:noreply, socket}
    end
  end

  def handle_event("unsubscribe", _input, socket) do
    case Material.unsubscribe_user(socket.assigns.media, socket.assigns.current_user) do
      :ok ->
        {:noreply,
         socket
         |> assign(:subscription, nil)}

      :error ->
        # TODO: throw some kind of error?
        {:noreply, socket}
    end
  end

  def render(assigns) do
    ~H"""
    <div class="flex items-center">
      <%= if @subscription do %>
        <button
          type="button"
          class={"text-sm inline-flex items-center gap-px " <> @subscribed_classes}
          phx-click="unsubscribe"
          phx-target={@myself}
          x-on:click={@js_on_unsubscribe}
        >
          <%= if @show_icon do %>
            <Heroicons.check mini class="h-5 w-5" />
          <% end %>
          <%= @subscribed_label %>
        </button>
      <% else %>
        <button
          type="button"
          class={"text-sm inline-flex items-center gap-px " <> @not_subscribed_classes}
          phx-click="subscribe"
          phx-target={@myself}
          x-on:click={@js_on_subscribe}
        >
          <%= if @show_icon do %>
            <Heroicons.plus_small mini class="h-5 w-5" />
          <% end %>
          <%= @not_subscribed_label %>
        </button>
      <% end %>
    </div>
    """
  end
end
