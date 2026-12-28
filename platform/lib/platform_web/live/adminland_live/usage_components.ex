defmodule PlatformWeb.AdminlandLive.UsageComponents do
  @moduledoc """
  Pieces shared by the usage page and its project and person pages.
  """
  use Phoenix.Component

  alias Phoenix.LiveView.JS
  alias Platform.Statistics.Query
  alias PlatformWeb.AdminlandLive.UsageState

  # Validated to be distinguishable next to each other, including by people who
  # are color blind. Don't reorder without checking that again.
  @palette [
    "#2a78d6",
    "#eb6834",
    "#1baf7a",
    "#eda100",
    "#e87ba4",
    "#008300",
    "#4a3aa7",
    "#e34948"
  ]
  @activity_colors Enum.zip(~w(edits comments uploads incidents other)a, @palette) |> Map.new()

  @muted_color "#94a3b8"
  @others_color "#d5dae1"

  # ---- Words ----

  @metric_labels %{
    contributions: "contributions",
    uploads: "uploads",
    edits: "edits",
    comments: "comments",
    incidents: "new incidents",
    active: "active people",
    signups: "new sign-ups"
  }
  def metric_label(metric), do: Map.fetch!(@metric_labels, metric)

  @activity_labels %{
    edits: "Edits",
    uploads: "Uploads",
    comments: "Comments",
    incidents: "New incidents",
    other: "Other"
  }
  def activity_label(activity), do: Map.fetch!(@activity_labels, activity)

  def role_label(:none), do: "Not a member now"
  def role_label(role), do: role |> to_string() |> String.replace("_", " ") |> String.capitalize()

  def month_label(<<year::binary-size(4), "-", month::binary-size(2)>>) do
    Calendar.strftime(Date.from_iso8601!("#{year}-#{month}-01"), "%b %Y")
  end

  def period_label(%{from: from, to: to}) do
    from_format = if from.year == to.year, do: "%b %-d", else: "%b %-d, %Y"
    Calendar.strftime(from, from_format) <> " – " <> Calendar.strftime(to, "%b %-d, %Y")
  end

  def bucket_noun(1), do: "day"
  def bucket_noun(7), do: "week"
  def bucket_noun(days), do: "#{div(days, 7)} weeks"

  # ---- Charts ----

  @doc """
  Decides which rows of a breakdown get a color in the chart: the first ones,
  in the order given, that had any activity. The rest are drawn as one "others"
  series so that the chart stays readable.

  Rows keep the color they have in `remembered`, a map from key to color, so
  that filtering or changing dates doesn't repaint what's left. Returns the
  rows with a `:color`, the chart's series, and the updated map.
  """
  def paint(rows, :activity, remembered) do
    rows = Enum.map(rows, &Map.put(&1, :color, @activity_colors[&1.key]))
    {rows, Enum.filter(rows, &(&1.current > 0)), remembered}
  end

  def paint(rows, _split, remembered) do
    visible = Enum.filter(rows, &(&1.current > 0))
    max = length(@palette)
    # "Others" should never stand for a single row
    {top, rest} = Enum.split(visible, if(length(visible) > max, do: max - 1, else: max))

    kept =
      Enum.reduce(top, %{}, fn %{key: key}, kept ->
        color = remembered[key]
        if is_nil(color) or color in Map.values(kept), do: kept, else: Map.put(kept, key, color)
      end)

    colors =
      Enum.reduce(top, kept, fn %{key: key}, colors ->
        Map.put_new_lazy(colors, key, fn -> hd(@palette -- Map.values(colors)) end)
      end)

    rows = Enum.map(rows, &Map.put(&1, :color, Map.get(colors, &1.key, @muted_color)))
    series = Enum.map(top, &Map.put(&1, :color, colors[&1.key]))

    others =
      if rest == [] do
        []
      else
        [
          %{
            key: "others",
            label: "#{length(rest)} others",
            color: @others_color,
            buckets: rest |> Enum.map(& &1.buckets) |> Enum.zip_with(&Enum.sum/1)
          }
        ]
      end

    {rows, series ++ others, Map.merge(remembered, colors)}
  end

  @doc """
  The data that the `UsageChart` hook in usage_chart.js draws.

  - `series`: stacked in order from the bottom.
  - `total`: the metric's entry from `Platform.Statistics.answer/1`.
  - `parts`: for metrics that can't be stacked, the breakdown rows to overlay on
    the total when pointed at.
  """
  def chart_data(%Query{} = query, series, total, opts \\ []) do
    window = Query.window(query)

    starts = Enum.map(0..(window.buckets - 1), &Date.add(query.from, &1 * window.bucket_days))

    Jason.encode!(%{
      title: opts[:title] || metric_label(query.metric),
      ticks: Enum.map(starts, &Calendar.strftime(&1, "%b %-d")),
      names:
        Enum.map(starts, fn start ->
          stop = Enum.min([Date.add(start, window.bucket_days - 1), query.to], Date)

          if start == stop,
            do: Calendar.strftime(start, "%a, %b %-d"),
            else: Calendar.strftime(start, "%b %-d") <> " – " <> Calendar.strftime(stop, "%b %-d")
        end),
      total: total.buckets,
      prior: if(Keyword.get(opts, :compare, true), do: total.prior_buckets),
      series:
        Enum.map(series, fn row ->
          %{key: to_string(row.key), label: row.label, color: row.color, values: row.buckets}
        end),
      parts: Map.new(opts[:parts] || [], &{to_string(&1.key), &1.buckets}),
      drillable: Keyword.get(opts, :drillable, false)
    })
  end

  @doc "A lone series showing the total, for when there is nothing to stack."
  def total_series(total, label),
    do: [%{key: "total", label: label, color: hd(@palette), buckets: total.buckets}]

  attr(:id, :string, required: true)

  @doc """
  Where the chart is drawn. Must be inside of an element with the `UsageChart`
  hook and the `chart_data/4` to draw.
  """
  def chart(assigns) do
    ~H"""
    <div id={@id} class="relative" phx-update="ignore" data-usage-plot>
      <svg class="block w-full" height="300" role="img"></svg>
      <div
        hidden
        class="absolute z-20 pointer-events-none bg-gray-900 text-white rounded-md shadow-lg px-3 py-2 text-xs w-56"
      >
      </div>
    </div>
    """
  end

  attr(:id, :string, required: true)
  attr(:chart, :string, required: true)
  attr(:series, :list, required: true)

  @doc "A chart by kind of activity that stands on its own, with a legend."
  def activity_chart(assigns) do
    ~H"""
    <div id={@id} phx-hook="UsageChart" data-chart={@chart}>
      <ul class="flex flex-wrap gap-x-4 gap-y-1 mb-3 text-sm text-gray-700">
        <li :for={row <- @series} class="flex items-center gap-2">
          <span class="h-3 w-3 rounded-sm" style={"background-color: #{row.color}"}></span>
          <%= row.label %>
          <span class="tabular-nums text-gray-500"><%= Formatter.format_number(row.current) %></span>
        </li>
      </ul>
      <.chart id={@id <> "-plot"} />
    </div>
    """
  end

  attr(:values, :list, required: true)
  attr(:color, :string, default: "#2a78d6")
  attr(:width, :integer, default: 96)
  attr(:class, :string, default: "")

  def sparkline(assigns) do
    max = Enum.max([1 | assigns.values])
    step = assigns.width / max(length(assigns.values) - 1, 1)

    points =
      assigns.values
      |> Enum.with_index()
      |> Enum.map_join(" ", fn {value, i} ->
        "#{Float.round(i * step, 1)},#{Float.round(24 - 24 * value / max, 1)}"
      end)

    assigns = assign(assigns, :points, points)

    ~H"""
    <svg
      width={@width}
      height="24"
      viewBox={"-2 -2 #{@width + 4} 28"}
      class={"block " <> @class}
      aria-hidden="true"
    >
      <polyline
        fill="none"
        stroke={@color}
        stroke-width="2"
        stroke-linejoin="round"
        stroke-linecap="round"
        points={@points}
      />
    </svg>
    """
  end

  # ---- Numbers ----

  attr(:current, :integer, required: true)
  attr(:prior, :integer, required: true)

  def change_chip(assigns) do
    percent =
      if assigns.prior > 0,
        do: round((assigns.current - assigns.prior) / assigns.prior * 100)

    assigns = assign(assigns, :percent, percent)

    ~H"""
    <%= cond do %>
      <% is_nil(@percent) and @current == 0 -> %>
        <span class="text-gray-500">&ndash;</span>
      <% is_nil(@percent) -> %>
        <span class="chip ~neutral">New</span>
      <% @percent > 0 -> %>
        <span class="chip ~positive tabular-nums whitespace-nowrap">
          &uarr; <%= Formatter.format_number(@percent) %>%
        </span>
      <% @percent < 0 -> %>
        <span class="chip ~critical tabular-nums whitespace-nowrap">
          &darr; <%= Formatter.format_number(-@percent) %>%
        </span>
      <% true -> %>
        <span class="chip ~neutral tabular-nums">0%</span>
    <% end %>
    """
  end

  attr(:label, :string, required: true)
  attr(:metric, :map, required: true)

  def stat_tile(assigns) do
    ~H"""
    <div class="bg-white px-4 py-6 sm:px-6">
      <dt class="text-sm font-medium text-gray-600"><%= @label %></dt>
      <dd class="mt-1 text-3xl font-medium tracking-tight tabular-nums text-gray-900">
        <%= Formatter.format_number(@metric.current) %>
      </dd>
      <dd class="mt-2 text-xs text-gray-600 flex flex-wrap items-center gap-2">
        <.change_chip current={@metric.current} prior={@metric.prior} />
        <span class="tabular-nums">from <%= Formatter.format_number(@metric.prior) %></span>
      </dd>
    </div>
    """
  end

  @doc """
  Shown in place of a page's numbers until it is connected.

  Pages are rendered twice when first opened: once as HTML, and again when the
  live view connects moments later. Counting is the slow part, so it waits.
  """
  def loading(assigns) do
    ~H"""
    <section role="status" aria-label="Loading usage" class="flex flex-col gap-5 animate-pulse">
      <div class="h-10 w-96 max-w-full rounded-lg bg-neutral-200"></div>
      <div class="h-32 rounded-lg bg-neutral-200"></div>
      <div class="h-96 rounded-lg bg-neutral-200"></div>
    </section>
    """
  end

  # ---- Controls ----

  attr(:state, :map, required: true)
  attr(:path, :any, required: true, doc: "A function from a new state to where it is shown")

  def range_picker(assigns) do
    ~H"""
    <div class="flex flex-wrap items-center gap-x-4 gap-y-3">
      <div
        class="flex items-center max-w-full overflow-x-auto gap-0.5 sm:gap-1 bg-neutral-200/70 rounded-lg p-1"
        role="group"
        aria-label="Time range"
      >
        <%= for {range, label} <- UsageState.ranges() ++ [{"custom", "Custom"}] do %>
          <.link
            patch={@path.(%{@state | range: range})}
            aria-current={if range == @state.range, do: "true"}
            class={
              "rounded-md transition px-2 sm:px-3 py-1.5 font-medium text-sm whitespace-nowrap " <>
                if(range == @state.range,
                  do: "bg-white shadow-sm text-urge-600",
                  else: "text-neutral-600 hover:text-neutral-900"
                )
            }
          >
            <%= label %>
          </.link>
        <% end %>
      </div>
      <span class="text-sm text-gray-600 tabular-nums"><%= period_label(@state) %></span>
    </div>
    """
  end

  attr(:state, :map, required: true)
  attr(:target, :any, required: true)

  @doc "Date inputs for a custom range. Sends `dates` to the target."
  def custom_dates(assigns) do
    ~H"""
    <form
      :if={@state.range == "custom"}
      id="usage-dates"
      phx-change="dates"
      phx-submit="dates"
      phx-target={@target}
      class="flex flex-wrap items-end gap-3"
    >
      <%= for {name, label, value} <- [{"from", "From", @state.from}, {"to", "To", @state.to}] do %>
        <label class="text-sm font-medium text-gray-700">
          <%= label %>
          <input
            type="date"
            id={"usage-dates-#{name}"}
            name={name}
            value={value}
            max={Date.utc_today()}
            phx-debounce="500"
            class="input-core block mt-1 border tabular-nums"
          />
        </label>
      <% end %>
    </form>
    """
  end

  @doc """
  Handles the `dates` event by going to the given path with the new dates. Does
  nothing while a date is incomplete, as it is when being typed.
  """
  def push_dates(socket, %{"from" => from, "to" => to}, path) do
    case UsageState.parse(%{"range" => "custom", "from" => from, "to" => to}) do
      %{range: "custom"} = dates ->
        state = %{socket.assigns.state | from: dates.from, to: dates.to}
        Phoenix.LiveView.push_patch(socket, to: path.(state))

      _ ->
        socket
    end
  end

  attr(:checked, :boolean, required: true)
  attr(:path, :string, required: true, doc: "Where to go when toggled")
  slot(:inner_block, required: true)

  def toggle(assigns) do
    ~H"""
    <button
      type="button"
      role="checkbox"
      aria-checked={to_string(@checked)}
      phx-click={JS.patch(@path)}
      class="inline-flex items-center gap-2 text-sm text-gray-700 hover:text-gray-900 py-1.5"
    >
      <.checkmark checked={@checked} />
      <%= render_slot(@inner_block) %>
    </button>
    """
  end

  attr(:checked, :boolean, required: true)

  def checkmark(assigns) do
    ~H"""
    <span class={
      "h-4 w-4 shrink-0 rounded border flex items-center justify-center transition " <>
        if(@checked, do: "bg-urge-600 border-urge-600", else: "bg-white border-gray-400")
    }>
      <Heroicons.check :if={@checked} mini class="h-3.5 w-3.5 text-white" />
    </span>
    """
  end
end
