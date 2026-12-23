defmodule PlatformWeb.MediaLive.TableRow do
  @moduledoc """
  A single incident in the table view.

  This is a live component so that each row is tracked individually: when one incident changes, we
  render and send that row, rather than the whole table (which can be several megabytes).
  """
  use PlatformWeb, :live_component

  alias Platform.Material.Media
  alias Platform.Permissions

  def update(%{media: media, current_user: current_user} = assigns, socket) do
    if unchanged?(assigns, socket.assigns) do
      {:ok, socket}
    else
      {:ok,
       socket
       |> assign(assigns)
       |> assign(:versions, Enum.filter(media.versions, &(&1.visibility == :visible)))
       |> assign(:is_sensitive, Media.is_sensitive(media))
       |> assign(:background_color, background_color(media))
       |> assign(:contributors, first_contributor(media, current_user))
       |> assign(
         :membership,
         Enum.find(current_user.memberships, &(&1.project_id == media.project_id))
       )}
    end
  end

  defp unchanged?(new_assigns, old_assigns) do
    Enum.all?(new_assigns, fn {key, value} -> Map.fetch(old_assigns, key) == {:ok, value} end)
  end

  defp first_contributor(media, current_user) do
    case Enum.find(media.updates, &Permissions.can_view_update?(current_user, &1)) do
      %{user: %{} = user} -> [user]
      _ -> []
    end
  end

  defp background_color(media) do
    case media.attr_sensitive do
      x when x == ["Not Sensitive"] or x == [] ->
        "bg-white group-hover:bg-neutral-50 hover:bg-neutral-50"

      ["Personal Information Visible"] ->
        "bg-orange-50"

      _ ->
        "bg-red-50"
    end
  end
end
