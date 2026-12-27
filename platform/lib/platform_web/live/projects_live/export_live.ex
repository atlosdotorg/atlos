defmodule PlatformWeb.ProjectsLive.ExportComponent do
  use PlatformWeb, :live_component

  import PlatformWeb.ExportComponents

  alias Platform.Exports.Export
  alias Platform.Permissions

  # The parent handles requests for exports, since it's the one that is told about their progress.
  # `exports` maps types of exports to the one that the user is waiting for or can download, if any.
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
              <.export_state export={@exports[:csv]} type="csv">
                <Heroicons.table_cells mini class="-ml-0.5 mr-2 h-5 w-5 opacity-75" />
                Spreadsheet (CSV)
              </.export_state>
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
              <.export_state export={@exports[:full]} type="full">
                <Heroicons.folder_arrow_down mini class="-ml-0.5 mr-2 h-5 w-5 opacity-75" />
                All Data & Media (ZIP)
              </.export_state>
            </div>
          </div>
        </.card>
        <p
          :if={Enum.any?(@exports, fn {_type, export} -> Export.active?(export) end)}
          class="sec-subhead mt-4"
        >
          You can leave this page. We'll notify you when your export is ready.
        </p>
      </div>
    </section>
    """
  end

  # The button to request an export turns into its progress, and then into a link to download it
  defp export_state(assigns) do
    ~H"""
    <div id={"export-#{@type}"} class="mt-4 lg:mt-0 shrink-0 text-sm text-gray-500 lg:text-right">
      <%= cond do %>
        <% is_nil(@export) -> %>
          <button
            type="button"
            phx-click="request_export"
            phx-value-type={@type}
            class="button ~urge @high"
          >
            <%= render_slot(@inner_block) %>
          </button>
        <% Export.active?(@export) -> %>
          <div class="w-56 text-left"><.export_progress export={@export} /></div>
        <% true -> %>
          <.export_download_link export={@export}>
            Download <%= format_size(@export.file_size) %>
          </.export_download_link>
          <p class="mt-2">
            Expires <.rel_time time={@export.expires_at} /> &middot;
            <button
              type="button"
              phx-click="request_export"
              phx-value-type={@type}
              class="text-button"
            >
              Export again
            </button>
          </p>
          <p :if={@export.missing_files > 0} class="mt-1 text-warning-700">
            <%= if @export.missing_files == 1 do %>
              1 file could not be retrieved. It's listed in MISSING.txt.
            <% else %>
              <%= Formatter.format_number(@export.missing_files) %> files could not be retrieved. They're listed in MISSING.txt.
            <% end %>
          </p>
      <% end %>
    </div>
    """
  end

  defp format_size(bytes) when bytes >= 1_000_000_000, do: "#{Float.round(bytes / 1.0e9, 1)} GB"
  defp format_size(bytes) when bytes >= 1_000_000, do: "#{Float.round(bytes / 1.0e6, 1)} MB"
  defp format_size(bytes), do: "#{ceil(bytes / 1000)} kB"
end
