defmodule PlatformWeb.ProjectsLive.ExportComponent do
  use PlatformWeb, :live_component

  alias Platform.Exports.Export
  alias Platform.Permissions

  # The parent handles requests for exports, since it's the one that is told about their progress, and
  # `exports` are the most recent ones.
  def render(assigns) do
    ~H"""
    <section class="flex flex-col lg:flex-row my-8">
      <div class="mb-4 lg:w-[20rem] lg:min-w-[20rem] lg:mr-20">
        <p class="sec-head text-xl">Export</p>
        <p class="sec-subhead">Export your data to other portable formats.</p>
      </div>
      <div class="grow">
        <div
          :if={feature_available?(:full_export)}
          class="rounded-md bg-blue-50 p-4 border-blue-600 border mb-8"
        >
          <div class="flex">
            <div class="flex-shrink-0">
              <Heroicons.information_circle mini class="h-5 w-5 text-blue-500" />
            </div>
            <div class="ml-3 flex-1 lg:flex flex-col text-sm text-blue-700 lg:justify-between prose prose-sm max-w-full">
              <p class="text-sm text-blue-700">
                Your data on Atlos is fully portable. You can export your project's data to a spreadsheet (CSV), or you can export all of your project's data and media to a zip file.
              </p>
              <details class="-mt-2">
                <summary class="text-sm text-blue-700 cursor-pointer font-medium">
                  Learn more about the structure of Atlos exports
                </summary>
                <div class="mt-2 text-sm text-blue-700">
                  <p>
                    <ul>
                      <li>
                        Spreadsheet (CSV) exports will contain a row for each incident in your project, as well as a link to each piece of attached source material. Files uploaded directly to Atlos are not included in CSV exports.
                      </li>
                      <li>
                        Full exports will create a zip file containing a folder for each incident in the project.
                      </li>
                      <li>
                        Each incident folder will contain a metadata.json file with the incident metadata,
                        an updates.json file with its updates, and a folder for each piece of source material attached to the incident.
                      </li>
                      <li>
                        In the source material folder, there will be a metadata.json file with the version metadata,
                        and a file for each artifact (file) associated with the version.
                      </li>
                    </ul>
                  </p>
                </div>
              </details>
            </div>
          </div>
        </div>
        <.card no_pad={true} class="grow border">
          <div class="divide-y grid grid-cols-1">
            <div class="lg:flex gap-4 justify-between py-4 px-5 sm:py-5">
              <div>
                <p class="sec-head">Export Incidents</p>
                <p class="sec-subhead">Export metadata about all incidents in this project.</p>
              </div>
              <div>
                <button
                  type="button"
                  phx-click="request_export"
                  phx-value-type="csv"
                  class="button ~urge @high"
                >
                  <Heroicons.table_cells mini class="-ml-0.5 mr-2 h-5 w-5 opacity-75" />
                  Spreadsheet (CSV)
                </button>
              </div>
            </div>

            <div
              :if={
                feature_available?(:full_export) and
                  Permissions.can_export_full?(@current_user, @project)
              }
              class="lg:flex gap-4 justify-between py-4 px-5 sm:py-5"
            >
              <div>
                <p class="sec-head">Full Export</p>
                <p class="sec-subhead mb-2">
                  Export all metadata and media in this project.
                  Note that this is an expensive operation and may take a long time to complete.
                </p>
              </div>
              <div>
                <button
                  type="button"
                  phx-click="request_export"
                  phx-value-type="full"
                  class="button ~urge @high"
                >
                  <Heroicons.folder_arrow_down mini class="-ml-0.5 mr-2 h-5 w-5 opacity-75" />
                  All Data & Media (ZIP)
                </button>
              </div>
            </div>

            <div :if={not Enum.empty?(@exports)} class="py-4 px-5 sm:py-5">
              <p class="sec-head">Recent Exports</p>
              <p class="sec-subhead">
                We'll send you a notification when an export is ready. You then have 24 hours to download it.
              </p>
              <ul class="mt-2 -mb-3 divide-y text-sm">
                <li :for={export <- @exports} id={"export-#{export.id}"} class="py-3">
                  <.export_row export={export} state={state(export)} />
                </li>
              </ul>
            </div>
          </div>
        </.card>
      </div>
    </section>
    """
  end

  defp export_row(assigns) do
    ~H"""
    <div class="flex flex-wrap items-center justify-between gap-x-4 gap-y-2">
      <div>
        <p class="font-medium text-gray-900"><%= title(@export) %></p>
        <p class="text-gray-500">Requested <.rel_time time={@export.inserted_at} /></p>
      </div>
      <div class="sm:text-right text-gray-500">
        <%= case @state do %>
          <% :queued -> %>
            <p>Waiting to start</p>
          <% :running -> %>
            <%= if @export.incidents_total do %>
              <p class="tabular-nums">
                <%= Formatter.format_number(@export.incidents_done) %> of <%= Formatter.format_number(
                  @export.incidents_total
                ) %> <%= if @export.incidents_total == 1, do: "incident", else: "incidents" %>
              </p>
              <div class="mt-2 h-1.5 w-56 rounded-full bg-gray-200 overflow-hidden">
                <div
                  class="h-full rounded-full bg-urge-600 transition-all"
                  style={"width: #{percentage(@export)}%"}
                />
              </div>
            <% else %>
              <p>Preparing</p>
            <% end %>
          <% :complete -> %>
            <%!-- In a new tab, so that this page stays connected --%>
            <a
              href={Routes.export_path(PlatformWeb.Endpoint, :download, @export.id)}
              target="_blank"
              class="text-button"
            >
              Download
            </a>
            <p>
              <%= format_size(@export.file_size) %> &middot; Expires
              <.rel_time time={@export.expires_at} />
            </p>
          <% :failed -> %>
            <p class="text-critical-600">Failed. Please try again.</p>
          <% :expired -> %>
            <p>Expired</p>
        <% end %>
      </div>
    </div>
    <p :if={@state == :complete and @export.missing_files > 0} class="mt-1 text-warning-700">
      <%= if @export.missing_files == 1 do %>
        1 file could not be retrieved. It's listed in MISSING.txt.
      <% else %>
        <%= Formatter.format_number(@export.missing_files) %> files could not be retrieved. They're listed in MISSING.txt.
      <% end %>
    </p>
    """
  end

  # Expired exports are only cleaned up once in a while
  defp state(%Export{status: :complete, expires_at: expires_at}) do
    if DateTime.compare(expires_at, DateTime.utc_now()) == :gt, do: :complete, else: :expired
  end

  defp state(%Export{status: status}), do: status

  defp title(%Export{type: :full}), do: "All data and media (ZIP)"

  # Exports from the incidents page can be of a search within the project
  defp title(%Export{type: :csv, params: params}) do
    filtered =
      Enum.any?(params, fn {key, value} ->
        key not in ["project_id", "sort"] and List.wrap(value) -- ["", nil] != []
      end)

    if filtered, do: "Search results (CSV)", else: "Spreadsheet (CSV)"
  end

  defp percentage(%Export{incidents_total: 0}), do: 100
  defp percentage(%Export{incidents_done: done, incidents_total: total}), do: done / total * 100

  defp format_size(bytes) when bytes >= 1_000_000_000, do: "#{Float.round(bytes / 1.0e9, 1)} GB"
  defp format_size(bytes) when bytes >= 1_000_000, do: "#{Float.round(bytes / 1.0e6, 1)} MB"
  defp format_size(bytes), do: "#{ceil(bytes / 1000)} kB"
end
