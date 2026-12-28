defmodule PlatformWeb.MediaLive.TimelineComponents do
  @moduledoc """
  Components for the timeline view of the incidents page: a chart of incidents over time, above a
  chronological feed that sits next to a map. Interactivity is set up by `assets/js/timeline.js`.
  """

  use Phoenix.Component

  import PlatformWeb.Components, only: [media_badges: 1]

  alias Platform.Material
  alias Platform.Material.Media
  alias Platform.Permissions

  # The assigned timeline; see `PlatformWeb.MediaLive.Index`
  attr(:timeline, :map, required: true)
  # The current page of incidents, in chronological order
  attr(:media, :list, required: true)
  attr(:current_user, :map, required: true)
  attr(:page, :integer, required: true)
  attr(:undated_link, :string, required: true)
  slot(:pagination)

  def timeline(assigns) do
    ~H"""
    <div class="flex flex-col gap-4 mb-8">
      <.chart_card timeline={@timeline} undated_link={@undated_link} />
      <div
        id="timeline"
        phx-hook="Timeline"
        data-page={@page}
        class="grid grid-cols-1 lg:grid-cols-2 lg:h-[calc(100vh-4rem)] lg:min-h-[30rem] bg-white border shadow-sm rounded-lg overflow-hidden"
      >
        <div hidden data-timeline-incidents={incidents_json(@timeline)} />
        <div class="flex flex-col min-h-0 lg:border-r">
          <div
            data-timeline-feed
            id="timeline-feed"
            class="grow min-h-0 relative overflow-y-auto max-h-[80vh] lg:max-h-none"
          >
            <.day
              :for={day <- group_by_day(@media)}
              date={day.date}
              media={day.media}
              count={Map.get(@timeline.counts, day.date, length(day.media))}
              current_user={@current_user}
            />
            <div :if={Enum.empty?(@media)} class="text-center px-4 py-16 text-sm">
              <h3 class="font-medium text-gray-900">No results</h3>
              <p class="mt-1 text-gray-500">
                <%= if is_nil(@timeline.date_min) and is_nil(@timeline.date_max) do %>
                  No incidents matched this criteria
                <% else %>
                  No incidents matched this criteria within the selected dates
                <% end %>
              </p>
            </div>
          </div>
          <div class="border-t px-4 py-2">
            <%= render_slot(@pagination) %>
          </div>
        </div>
        <div class="hidden lg:block relative min-h-0">
          <div id="timeline-map" phx-update="ignore" class="h-full">
            <div data-timeline-map class="h-full w-full"></div>
            <div class="absolute top-3 left-3 bg-white border shadow-sm rounded-md px-3 py-1.5 text-sm">
              <span data-timeline-map-label class="font-medium text-gray-900"></span>
              <span data-timeline-map-count class="text-gray-500 ml-1"></span>
            </div>
            <button
              type="button"
              data-timeline-style-toggle
              class="absolute bottom-8 right-3 rounded-full bg-white border shadow h-10 w-10 flex items-center justify-around"
            >
              <Heroicons.square_3_stack_3d mini class="opacity-75 h-5 w-5" />
              <span class="sr-only">Toggle satellite imagery</span>
            </button>
          </div>
        </div>
      </div>
    </div>
    """
  end

  attr(:timeline, :map, required: true)
  attr(:undated_link, :string, required: true)

  defp chart_card(assigns) do
    assigns =
      assign(
        assigns,
        :has_date_filter,
        not is_nil(assigns.timeline.date_min) or not is_nil(assigns.timeline.date_max)
      )

    ~H"""
    <section class="bg-white border shadow-sm rounded-lg p-4" aria-label="Incidents by date">
      <div class="flex flex-wrap items-center gap-x-4 gap-y-1 text-sm mb-3 min-h-[1.5rem]">
        <%= if @has_date_filter do %>
          <span id="timeline-selected-dates" class="font-medium text-gray-900">
            <%= describe_dates(@timeline.date_min, @timeline.date_max) %>
          </span>
          <button
            type="button"
            class="text-button text-urge-600"
            phx-click="filter_dates"
            phx-value-min=""
            phx-value-max=""
          >
            Clear dates
          </button>
        <% else %>
          <span class="font-medium text-gray-900">All dates</span>
          <span :if={@timeline.chart} class="text-gray-500">
            Click or drag across the chart to filter by date
          </span>
        <% end %>
        <span class="grow" />
        <.link
          :if={@timeline.undated_count > 0}
          patch={@undated_link}
          data-timeline-undated-link
          class="text-button text-gray-600"
        >
          No date yet
          <span class="font-medium text-gray-900 ml-1">
            <%= pluralize(@timeline.undated_count) %>
          </span>
        </.link>
      </div>
      <%= if @timeline.chart do %>
        <div
          id="timeline-chart"
          phx-hook="TimelineChart"
          data-min={@timeline.date_min}
          data-max={@timeline.date_max}
          class="relative cursor-pointer select-none touch-pan-y"
          role="img"
          aria-label={"Chart of incidents by date, from #{format_date(@timeline.chart.first)} to #{format_date(@timeline.chart.last)}. The Date filter above selects the same dates."}
        >
          <div class="relative h-20 border-b border-gray-300">
            <div
              :if={@timeline.chart.selection}
              id="timeline-selection"
              class="absolute inset-y-0 bg-urge-100 border-x border-urge-400"
              style={"left: #{@timeline.chart.selection.left}%; width: #{@timeline.chart.selection.width}%"}
            />
            <div class="absolute inset-0">
              <div
                :for={bar <- @timeline.chart.bars}
                data-timeline-bar
                data-first={bar.first}
                data-last={bar.last}
                data-label={bar.label}
                data-count={bar.count}
                class="absolute inset-y-0 flex items-end justify-center"
                style={"left: #{bar.left}%; width: #{bar.width}%"}
              >
                <div
                  :if={bar.count > 0}
                  class={"w-[calc(100%-2px)] max-w-[24px] min-w-[1px] min-h-[3px] rounded-t " <> if(in_dates?(bar, @timeline), do: "bg-urge-500", else: "bg-gray-300")}
                  style={"height: #{bar.height}%"}
                />
              </div>
            </div>
          </div>
          <div class="relative h-5 mt-1 text-xs text-gray-500" aria-hidden="true">
            <span
              :for={{tick, index} <- Enum.with_index(@timeline.chart.ticks)}
              class={"absolute whitespace-nowrap " <> if(shown_on_small_screens?(tick, index, length(@timeline.chart.ticks)), do: "", else: "hidden sm:inline")}
              style={"left: #{tick.left}%"}
            >
              <%= tick.label %>
            </span>
          </div>
          <div id="timeline-chart-preview" phx-update="ignore" class="pointer-events-none">
            <div data-timeline-preview class="hidden absolute top-0 h-20"></div>
            <div
              data-timeline-tip
              class="hidden absolute bottom-full mb-1 whitespace-nowrap bg-gray-900 text-white text-xs rounded px-2 py-1 z-10"
            >
            </div>
          </div>
        </div>
      <% else %>
        <p class="text-sm text-gray-500">
          None of these incidents have a date yet. Once they do, they'll appear here.
        </p>
      <% end %>
    </section>
    """
  end

  # Either a date or `nil`, for incidents without one
  attr(:date, :any, required: true)
  attr(:media, :list, required: true)
  attr(:count, :integer, required: true)
  attr(:current_user, :map, required: true)

  defp day(assigns) do
    ~H"""
    <section
      id={"timeline-day-#{@date || "undated"}"}
      data-timeline-day={@date || ""}
      data-label={if @date, do: Calendar.strftime(@date, "%a %-d %b %Y"), else: "No date yet"}
      class="group/day"
    >
      <h3 class="sticky top-0 z-10 bg-gray-50 border-b px-4 py-2 text-sm flex items-baseline gap-2 border-l-4 border-l-transparent group-data-[active]/day:border-l-urge-500">
        <%= if @date do %>
          <span class="font-semibold text-gray-900"><%= format_date(@date) %></span>
          <span class="text-gray-500"><%= Calendar.strftime(@date, "%A") %></span>
        <% else %>
          <span class="font-semibold text-gray-900">No date yet</span>
        <% end %>
        <span class="grow" />
        <span class="text-gray-500"><%= pluralize(@count) %></span>
      </h3>
      <.row :for={media <- @media} media={media} current_user={@current_user} />
    </section>
    """
  end

  attr(:media, :map, required: true)
  attr(:current_user, :map, required: true)

  defp row(assigns) do
    ~H"""
    <%= if Permissions.can_view_media?(@current_user, @media) do %>
      <.link
        navigate={"/incidents/#{@media.slug}"}
        data-timeline-row={@media.slug}
        class="flex items-start gap-3 px-4 py-3 border-b hover:bg-gray-50 data-[highlighted]:bg-urge-50 transition-colors"
      >
        <%!-- Matches the incident's dot on the map; hollow if it isn't on the map --%>
        <span
          class={"shrink-0 h-3 w-3 mt-1.5 rounded-full " <> if(@media.attr_geolocation, do: "", else: "border-2 border-gray-300")}
          style={if @media.attr_geolocation, do: "background-color: #{color(@media)}"}
        />
        <span class="shrink-0 w-11 font-mono text-sm text-gray-600 pt-0.5">
          <%= if @media.attr_time do %>
            <%= format_time(@media.attr_time) %>
          <% else %>
            <span aria-hidden="true" class="text-gray-400">--:--</span>
            <span class="sr-only">No time</span>
          <% end %>
        </span>
        <.thumbnail media={@media} />
        <span class="min-w-0 grow flex flex-col gap-1.5">
          <span class="text-xs text-gray-500 font-mono"><%= Media.slug_to_display(@media) %></span>
          <span class="text-sm text-gray-900 line-clamp-2 break-words">
            <%= @media.attr_description %>
          </span>
          <span class="flex flex-wrap items-center gap-1">
            <%!-- The date is already in the heading --%>
            <.media_badges media={%{@media | attr_date: nil}} />
            <span :if={is_nil(@media.attr_geolocation)} class="text-xs text-gray-500">
              No location
            </span>
          </span>
        </span>
      </.link>
    <% else %>
      <div class="px-4 py-3 border-b text-sm text-gray-500">Hidden or Unavailable</div>
    <% end %>
    """
  end

  attr(:media, :map, required: true)

  defp thumbnail(assigns) do
    assigns = assign(assigns, :thumb, Material.media_thumbnail(assigns.media))

    ~H"""
    <span class="shrink-0 h-14 w-20 rounded overflow-hidden bg-gray-100 text-gray-400 flex items-center justify-center grayscale">
      <%= cond do %>
        <% is_nil(@thumb) -> %>
          <Heroicons.photo class="h-5 w-5" />
        <% Media.is_graphic(@media) -> %>
          <Heroicons.eye_slash class="h-5 w-5" />
        <% true -> %>
          <img class="sr-hide h-full w-full object-cover" src={@thumb} alt="" loading="lazy" />
      <% end %>
    </span>
    """
  end

  defp group_by_day(media) do
    media
    |> Enum.chunk_by(& &1.attr_date)
    |> Enum.map(&%{date: hd(&1).attr_date, media: &1})
  end

  defp incidents_json(timeline) do
    timeline.items
    |> Enum.map(fn item ->
      {lon, lat} = if item.geolocation, do: item.geolocation.coordinates, else: {nil, nil}

      %{
        slug: item.slug,
        date: item.date || "",
        time: item.time && format_time(item.time),
        color: color(item),
        lat: lat,
        lon: lon
      }
    end)
    |> Jason.encode!()
  end

  # Small screens have room for the first label (which is the longest), and a few of the rest
  defp shown_on_small_screens?(tick, index, count) do
    index == 0 or
      (tick.left > 28 and tick.left < 90 and (count <= 4 or rem(index, 3) == 0))
  end

  # Whether any part of the bar is within the selected dates
  defp in_dates?(bar, %{date_min: min, date_max: max}) do
    (is_nil(min) or Date.compare(bar.last, min) != :lt) and
      (is_nil(max) or Date.compare(bar.first, max) != :gt)
  end

  defp describe_dates(date, date), do: format_date(date)
  defp describe_dates(min, nil), do: "From #{format_date(min)}"
  defp describe_dates(nil, max), do: "Until #{format_date(max)}"
  defp describe_dates(min, max), do: "#{format_date(min)} – #{format_date(max)}"

  defp format_date(date), do: Calendar.strftime(date, "%-d %b %Y")

  # The color of the incident's project, with the same fallback as the map view
  defp color(%{display_color: color}), do: color || "#60a5fa"

  defp format_time(time), do: Calendar.strftime(time, "%H:%M")

  defp pluralize(1), do: "1 incident"
  defp pluralize(count), do: "#{count} incidents"
end
