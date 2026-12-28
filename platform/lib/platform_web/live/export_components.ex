defmodule PlatformWeb.ExportComponents do
  @moduledoc """
  Shows users how their exports are progressing. See `PlatformWeb.ExportHelpers`.
  """
  use PlatformWeb, :component

  alias Platform.Exports.Export

  attr :export, Export, required: true

  def export_progress(assigns) do
    ~H"""
    <p class="text-sm text-gray-700 tabular-nums">
      <%= cond do %>
        <% @export.status == :queued -> %>
          Waiting to start
        <% is_nil(@export.incidents_total) -> %>
          Preparing
        <% true -> %>
          <%= Formatter.format_number(@export.incidents_done) %> of <%= Formatter.format_number(
            @export.incidents_total
          ) %> <%= Platform.Utils.pluralize(@export.incidents_total, "incident") %>
      <% end %>
    </p>
    <div
      class="mt-2 h-1.5 w-full rounded-full bg-gray-200 overflow-hidden"
      role="progressbar"
      aria-label="Export progress"
      aria-valuemin="0"
      aria-valuemax="100"
      aria-valuenow={round(percentage(@export))}
    >
      <div
        class="h-full rounded-full bg-urge-600 transition-all"
        style={"width: #{percentage(@export)}%"}
      />
    </div>
    """
  end

  # When we try again, the numbers are still those of the previous attempt
  defp percentage(%Export{status: :queued}), do: 0
  defp percentage(%Export{incidents_total: nil}), do: 0
  defp percentage(%Export{incidents_total: 0}), do: 100
  defp percentage(%Export{incidents_done: done, incidents_total: total}), do: done / total * 100

  attr :export, Export, required: true
  slot :inner_block, required: true

  def export_download_link(assigns) do
    ~H"""
    <%!-- In a new tab, so that this page stays connected --%>
    <a
      href={Routes.export_path(PlatformWeb.Endpoint, :download, @export.id)}
      target="_blank"
      class="button ~urge @high"
    >
      <Heroicons.arrow_down_tray mini class="-ml-0.5 mr-2 h-5 w-5 opacity-75" />
      <%= render_slot(@inner_block) %>
    </a>
    """
  end

  attr :export, Export, required: true

  @doc """
  Sends `close_modal` and `retry_export` events.
  """
  def export_dialog(assigns) do
    ~H"""
    <.modal target={} id="export-dialog">
      <div id="export-dialog-content">
        <%= case @export.status do %>
          <% :complete -> %>
            <p id="modal-title" class="sec-head" aria-live="polite">Your export is ready</p>
            <p class="sec-subhead">Your download should start automatically.</p>
          <% :failed -> %>
            <p id="modal-title" class="sec-head" aria-live="polite">
              We couldn't prepare your export
            </p>
            <p class="sec-subhead">Please try again, or contact us if this keeps happening.</p>
          <% _ -> %>
            <p id="modal-title" class="sec-head" aria-live="polite">Preparing your export</p>
            <div class="mt-4"><.export_progress export={@export} /></div>
            <p class="sec-subhead mt-4">
              You can close this. We'll send the download link to your notifications.
            </p>
        <% end %>
      </div>
      <div class="mt-6 flex justify-end gap-2">
        <button type="button" phx-click="close_modal" class="base-button">Close</button>
        <.export_download_link :if={@export.status == :complete} export={@export}>
          Download
        </.export_download_link>
        <button
          :if={@export.status == :failed}
          type="button"
          phx-click="retry_export"
          class="button ~urge @high"
        >
          <Heroicons.arrow_path mini class="-ml-0.5 mr-2 h-5 w-5 opacity-75" /> Try again
        </button>
      </div>
    </.modal>
    """
  end
end
