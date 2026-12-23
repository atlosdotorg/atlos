defmodule PlatformWeb.ExportHelpers do
  @moduledoc """
  Lets users export data from a LiveView, and downloads the export once it's ready.

  LiveViews need to call `subscribe_to_exports/1` when they're mounted, and `handle_export_update/2` when
  they receive an `{:export_updated, export}` message.
  """

  import Phoenix.Component
  import Phoenix.LiveView

  alias Platform.Exports
  alias PlatformWeb.Router.Helpers, as: Routes

  def subscribe_to_exports(socket) do
    if connected?(socket), do: Exports.subscribe(socket.assigns.current_user)

    # The exports that were requested from this page, and that we should download when they're ready. If the
    # page reconnects, we forget about them; the user will still get a notification.
    assign(socket, :awaited_exports, MapSet.new())
  end

  def request_export(socket, type, params) do
    case Exports.request_export(socket.assigns.current_user, type, params) do
      {:ok, export} ->
        socket
        |> update(:awaited_exports, &MapSet.put(&1, export.id))
        |> put_flash(
          :info,
          "We're preparing your export. It will download as soon as it's ready. If you leave this page, you'll find it in your notifications."
        )

      {:error, :unauthorized} ->
        put_flash(socket, :error, "You don't have permission to export this data.")

      {:error, _} ->
        put_flash(socket, :error, "We couldn't start your export. Please try again.")
    end
  end

  def handle_export_update(socket, export) do
    if export.id in socket.assigns.awaited_exports and not Exports.Export.active?(export) do
      socket
      |> update(:awaited_exports, &MapSet.delete(&1, export.id))
      |> clear_flash(:info)
      |> finish(export)
    else
      socket
    end
  end

  defp finish(socket, export) do
    cond do
      Exports.can_download?(socket.assigns.current_user, export) ->
        socket
        |> push_event("download", %{url: Routes.export_path(socket, :download, export.id)})
        |> put_flash(:info, "Your export is ready. Your download should start automatically.")

      export.status == :complete ->
        put_flash(socket, :error, "You don't have permission to download this export.")

      true ->
        put_flash(socket, :error, "We couldn't prepare your export. Please try again.")
    end
  end
end
