defmodule PlatformWeb.ExportHelpers do
  @moduledoc """
  Lets users export data from a LiveView, and downloads the export once it's ready.

  LiveViews need to call `subscribe_to_exports/1` when they're mounted, and `handle_export_update/2` when
  they receive an `{:export_updated, export}` message. To show the progress in a dialog, they also need to
  render `PlatformWeb.ExportComponents.export_dialog/1` and handle its events.
  """

  import Phoenix.Component
  import Phoenix.LiveView

  alias Platform.Exports
  alias Platform.Exports.Export
  alias PlatformWeb.Router.Helpers, as: Routes

  def subscribe_to_exports(socket) do
    if connected?(socket), do: Exports.subscribe(socket.assigns.current_user)

    socket
    # The exports that were requested from this page, and that we should download when they're ready. If the
    # page reconnects, we forget about them; the user will still get a notification.
    |> assign(:awaited_exports, MapSet.new())
    # The export that the dialog is about, if it's open
    |> assign(:export_dialog, nil)
  end

  def request_export(socket, type, params) do
    case start_export(socket, type, params) do
      {:ok, _export, socket} -> socket
      {:error, socket} -> socket
    end
  end

  @doc """
  Like `request_export/3`, but shows the progress in a dialog. If the user is already waiting for the same
  export, this opens its dialog again.
  """
  def request_export_with_dialog(socket, type, params) do
    case start_export(socket, type, params) do
      # Once an export has failed, it no longer knows what it was of
      {:ok, export, socket} ->
        assign(socket, :export_dialog, %{export: export, type: type, params: params})

      {:error, socket} ->
        close_export_dialog(socket)
    end
  end

  def retry_export(%{assigns: %{export_dialog: %{type: type, params: params}}} = socket),
    do: request_export_with_dialog(socket, type, params)

  # The dialog was closed in the meantime
  def retry_export(socket), do: socket

  def close_export_dialog(socket), do: assign(socket, :export_dialog, nil)

  defp start_export(socket, type, params) do
    # An earlier export's result would be confusing
    socket = clear_flash(socket)

    case Exports.request_export(socket.assigns.current_user, type, params) do
      {:ok, export} ->
        {:ok, export, update(socket, :awaited_exports, &MapSet.put(&1, export.id))}

      {:error, :unauthorized} ->
        {:error, put_flash(socket, :error, "You don't have permission to export this data.")}

      {:error, _} ->
        {:error, put_flash(socket, :error, "We couldn't start your export. Please try again.")}
    end
  end

  def handle_export_update(socket, export) do
    if export.id in socket.assigns.awaited_exports do
      if Export.active?(export) do
        update_dialog(socket, export)
      else
        socket
        |> update(:awaited_exports, &MapSet.delete(&1, export.id))
        |> finish(export)
      end
    else
      socket
    end
  end

  defp finish(socket, export) do
    cond do
      Exports.can_download?(socket.assigns.current_user, export) ->
        socket
        |> push_event("download", %{url: Routes.export_path(socket, :download, export.id)})
        |> update_dialog(export, fn socket ->
          put_flash(
            socket,
            :info,
            "Your export is ready. Your download should start automatically."
          )
        end)

      export.status == :complete ->
        socket = if in_dialog?(socket, export), do: close_export_dialog(socket), else: socket
        put_flash(socket, :error, "You don't have permission to download this export.")

      true ->
        update_dialog(
          socket,
          export,
          &put_flash(&1, :error, "We couldn't prepare your export. Please try again.")
        )
    end
  end

  defp in_dialog?(socket, export),
    do: match?(%{export: %{id: id}} when id == export.id, socket.assigns.export_dialog)

  # Falls back to `otherwise` if the export isn't the one that the dialog shows
  defp update_dialog(socket, export, otherwise \\ & &1) do
    if in_dialog?(socket, export),
      do: update(socket, :export_dialog, &%{&1 | export: export}),
      else: otherwise.(socket)
  end
end
