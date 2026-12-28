defmodule PlatformWeb.AdminlandLive.UsageDashboardLive do
  @moduledoc """
  Adminland's usage page: headline numbers, a chart of one of them, and a
  breakdown to drill into.

  What it shows is a `UsageState`, which is kept in the URL. Dates and filters
  apply to everything on the page.
  """
  use PlatformWeb, :live_component

  import Ecto.Query, only: [from: 2]
  import PlatformWeb.AdminlandLive.UsageComponents

  alias Platform.Accounts.User
  alias Platform.Projects.Project
  alias Platform.Repo
  alias Platform.Statistics
  alias Platform.Statistics.Query
  alias PlatformWeb.AdminlandLive.UsageState

  @rows_shown 10
  @search_limit 8

  @tiles [
    contributions: "Contributions",
    uploads: "Uploads",
    incidents: "New incidents",
    active: "Active people"
  ]

  @split_labels [
    total: "total",
    activity: "activity",
    project: "project",
    person: "person",
    role: "project role",
    month: "sign-up month",
    source: "people vs. API"
  ]

  @views [
    {"Uploads by project", "Which projects are adding source material",
     [metric: :uploads, split: :project]},
    {"Who dropped off", "People, biggest falls first",
     [split: :person, sort: :change, order: :asc, include_api: false]},
    {"Active people by project", "How many people each project really has",
     [metric: :active, split: :project]},
    {"Newer and longtime volunteers", "Active people by the month they signed up",
     [metric: :active, split: :month, range: "4w", sort: :label, order: :asc]},
    {"People vs. API", "How much activity is automated", [split: :source, range: "1y"]}
  ]

  def mount(socket) do
    {:ok,
     socket
     |> assign(:state, nil)
     |> assign(:undo, [])
     |> assign(:colors, %{})
     |> assign(:menu, nil)
     |> assign(:search, "")
     |> assign(:show_all, false)}
  end

  def update(assigns, socket) do
    state = UsageState.parse(assigns.params)
    socket = assign(socket, assigns)

    if connected?(socket), do: {:ok, show(socket, state)}, else: {:ok, socket}
  end

  defp show(socket, state) do
    socket
    |> remember(state)
    |> assign(:state, state)
    |> update(:menu, &if(&1 == "views", do: nil, else: &1))
    |> load()
  end

  # Keep track of the questions that led here so that they can be undone.
  # Arriving at the last one means that we went back, whichever way.
  defp remember(%{assigns: %{state: nil}} = socket, _state), do: socket

  defp remember(%{assigns: %{state: current, undo: undo}} = socket, state) do
    cond do
      UsageState.same_question?(current, state) ->
        socket

      undo != [] and UsageState.same_question?(hd(undo), state) ->
        socket |> assign(:undo, tl(undo)) |> assign(:show_all, false)

      true ->
        socket |> assign(:undo, Enum.take([current | undo], 50)) |> assign(:show_all, false)
    end
  end

  defp load(%{assigns: %{state: state, colors: colors}} = socket) do
    query = UsageState.to_query(state)
    %{metrics: summary, rows: rows} = Statistics.answer(query)
    total = summary[state.metric]

    rows = rows |> add_labels(state.split) |> sort(state)
    {rows, series, split_colors} = paint(rows, state.split, colors[state.split] || %{})

    rows = Enum.map(rows, &Map.put(&1, :drill, UsageState.drill(state, &1.id)))
    # People who are active in several rows would be stacked several times over
    stacked = rows != [] and state.metric != :active
    title = metric_label(state.metric)

    chart =
      chart_data(
        query,
        if(stacked, do: series, else: total_series(total, title)),
        total,
        title: "#{title} by #{@split_labels[state.split]}",
        compare: state.compare,
        parts: if(stacked, do: [], else: rows),
        drillable: stacked
      )

    socket
    |> assign(:summary, summary)
    |> assign(:total, total)
    |> assign(:rows, rows)
    |> assign(:stacked, stacked)
    |> assign(:chart, chart)
    |> assign(:unit, bucket_noun(Query.window(query).bucket_days))
    |> assign(:colors, Map.put(colors, state.split, split_colors))
    |> assign(:project_names, project_names(state.filters[:project] || []))
  end

  # ---- Labels and order ----

  # `key` identifies a row in the database and `id` in the URL. They only differ
  # for people, who go by username.
  defp add_labels(rows, split) do
    names = names(split, Enum.map(rows, & &1.key))

    Enum.map(rows, fn %{key: key} = row ->
      label = row_label(split, key, names)

      Map.merge(row, %{
        label: label,
        id: if(split == :person and key != :api, do: label, else: key)
      })
    end)
  end

  defp names(:project, keys), do: project_names(for key <- keys, is_binary(key), do: key)

  defp names(:person, keys) do
    ids = for key <- keys, is_binary(key), do: key
    from(u in User, where: u.id in ^ids, select: {u.id, u.username}) |> Repo.all() |> Map.new()
  end

  defp names(_split, _keys), do: %{}

  defp project_names(ids),
    do: from(p in Project, where: p.id in ^ids, select: {p.id, p.name}) |> Repo.all() |> Map.new()

  defp row_label(:activity, key, _names), do: activity_label(key)
  defp row_label(:source, :people, _names), do: "People"
  defp row_label(_split, :api, _names), do: "API"
  defp row_label(:project, :none, _names), do: "No project"
  defp row_label(:role, key, _names), do: role_label(key)
  defp row_label(:month, key, _names), do: month_label(key)
  defp row_label(split, key, names) when split in [:project, :person], do: names[key]

  defp sort(rows, state) do
    rows
    |> Enum.sort_by(&{-&1.current, -&1.prior, &1.label})
    |> Enum.sort_by(&sort_value(&1, state), state.order)
  end

  # Months should be in calendar order rather than alphabetical
  defp sort_value(row, %{sort: :label, split: :month}), do: to_string(row.key)
  defp sort_value(row, %{sort: :label}), do: String.downcase(row.label)
  defp sort_value(row, %{sort: :current}), do: row.current
  defp sort_value(row, %{sort: :prior}), do: row.prior
  # Growth from nothing is the most there is
  defp sort_value(%{prior: 0}, %{sort: :change}), do: :infinite
  defp sort_value(row, %{sort: :change}), do: (row.current - row.prior) / row.prior

  # ---- Events ----

  def handle_event("ask", params, socket) do
    params = Map.merge(%{"split" => nil}, params)
    state = socket.assigns.state

    changes =
      UsageState.parse(%{
        "metric" => params["metric"],
        "split" => params["split"] || to_string(state.split)
      })

    {:noreply, go(socket, UsageState.change(state, metric: changes.metric, split: changes.split))}
  end

  def handle_event("dates", params, socket),
    do: {:noreply, push_dates(socket, params, &UsageState.path/1)}

  def handle_event("open_menu", %{"menu" => menu}, socket) when menu in ["views", "filter"] do
    menu = if socket.assigns.menu == menu, do: nil, else: menu
    {:noreply, socket |> assign(:menu, menu) |> assign(:search, "") |> assign_options()}
  end

  def handle_event("close_menu", _params, socket), do: {:noreply, assign(socket, :menu, nil)}

  def handle_event("search", %{"search" => search}, socket),
    do: {:noreply, socket |> assign(:search, search) |> assign_options()}

  # Not named "value", which browsers would replace with that of the button
  def handle_event("toggle_filter", %{"dim" => dim, "option" => option}, socket) do
    case UsageState.parse_filter_param(dim, option) do
      nil ->
        {:noreply, socket}

      {dim, value} ->
        {:noreply, go(socket, UsageState.toggle_filter(socket.assigns.state, dim, value))}
    end
  end

  def handle_event("show_all", _params, socket),
    do: {:noreply, assign(socket, :show_all, not socket.assigns.show_all)}

  defp go(socket, state), do: push_patch(socket, to: UsageState.path(state))

  # ---- The filter menu ----

  defp assign_options(%{assigns: %{menu: "filter", search: search, state: state}} = socket) do
    term = "%" <> String.replace(String.trim(search), ~r/[\\%_]/, "\\\\\\0") <> "%"
    matches = &String.contains?(String.downcase(&1), String.downcase(String.trim(search)))

    projects =
      from(p in Project,
        where: ilike(p.name, ^term),
        order_by: [desc: p.active, asc: p.name],
        limit: @search_limit,
        select: {p.id, p.name}
      )
      |> Repo.all()

    people =
      from(u in User,
        where: ilike(u.username, ^term) and u.username != "Atlos",
        order_by: u.username,
        limit: @search_limit,
        select: {u.username, u.username}
      )
      |> Repo.all()

    fixed = fn dim, values ->
      for value <- values,
          label = filter_label(dim, value, %{}),
          matches.(label),
          do: {value, label}
    end

    activities =
      if state.metric in [:contributions, :active],
        do: fixed.(:activity, Query.activities()),
        else: []

    options = [
      {:project, "Projects", projects},
      {:person, "People", people},
      {:activity, "Activity", activities},
      {:role, "Project role", fixed.(:role, UsageState.roles() ++ [:none])},
      {:source, "Source", fixed.(:source, [:people, :api])}
    ]

    assign(socket, :options, Enum.reject(options, fn {_, _, values} -> values == [] end))
  end

  defp assign_options(socket), do: socket

  defp filter_label(:activity, value, _), do: activity_label(value)
  defp filter_label(:project, value, names), do: names[value] || "Unknown project"
  defp filter_label(:person, value, _), do: value
  defp filter_label(:role, value, _), do: role_label(value)
  defp filter_label(:source, :people, _), do: "People"
  defp filter_label(:source, :api, _), do: "API"
  defp filter_label(:month, value, _), do: "Signed up #{month_label(value)}"

  @plurals %{
    activity: "activities",
    project: "projects",
    person: "people",
    role: "roles",
    source: "sources",
    month: "sign-up months"
  }
  defp chip_label({dim, values}, _names) when length(values) > 2,
    do: "#{length(values)} #{@plurals[dim]}"

  defp chip_label({dim, values}, names),
    do: Enum.map_join(values, " or ", &filter_label(dim, &1, names))

  # ---- Rendering ----

  # Leaving activity behind when moving to a metric that already is one
  defp tile_path(state, :contributions),
    do: UsageState.path(UsageState.change(state, metric: :contributions, split: :activity))

  defp tile_path(state, metric),
    do: UsageState.path(UsageState.change(state, metric: metric, split: tile_split(state)))

  defp tile_split(%{split: :activity}), do: :project
  defp tile_split(%{split: split}), do: split

  defp without_filter(state, dim),
    do: UsageState.change(state, filters: Map.delete(state.filters, dim))

  # Names and months read best ascending, and changes with the falls first
  defp sort_path(%{sort: sort, order: order} = state, sort),
    do: UsageState.path(%{state | order: if(order == :asc, do: :desc, else: :asc)})

  defp sort_path(state, sort) do
    order = if sort in [:label, :change], do: :asc, else: :desc
    UsageState.path(%{state | sort: sort, order: order})
  end

  defp view_path(changes),
    do: UsageState.path(UsageState.change(UsageState.parse(%{}), changes))

  defp share(%{total: %{current: 0}}, _row), do: 0
  defp share(%{total: %{current: total}}, row), do: round(row.current / total * 100)

  defp hint(%{rows: [], unit: unit}), do: "Per #{unit}."

  defp hint(%{stacked: true, unit: unit}),
    do: "Per #{unit}. Click a color or a row to look closer."

  defp hint(%{unit: unit}),
    do: "Per #{unit}, each person counted once. Point at a row to see its part."

  @row_headings %{
    activity: "Activity",
    project: "Project",
    person: "Person",
    role: "Project role",
    month: "Signed up",
    source: "Source"
  }

  attr(:state, :map, required: true)
  attr(:column, :atom, required: true)
  attr(:label, :string, required: true)
  attr(:class, :string, default: "text-right px-2")

  defp heading(assigns) do
    assigns = assign(assigns, :sorted, assigns.state.sort == assigns.column)

    ~H"""
    <th
      scope="col"
      class={"font-medium " <> @class}
      aria-sort={if @sorted, do: if(@state.order == :asc, do: "ascending", else: "descending")}
    >
      <.link
        patch={sort_path(@state, @column)}
        replace
        class={
          "py-2.5 inline-flex items-center gap-1 hover:text-gray-900 " <>
            if(@sorted, do: "text-gray-900", else: "") <>
            if(@column == :label, do: " flex-row-reverse", else: "")
        }
      >
        <svg
          class={"h-3 w-3 " <> if(@sorted, do: "", else: "opacity-0")}
          viewBox="0 0 12 12"
          fill="currentColor"
          aria-hidden="true"
        >
          <path d={if @state.order == :asc, do: "M6 3l4 6H2z", else: "M6 9L2 3h8z"} />
        </svg>
        <%= @label %>
      </.link>
    </th>
    """
  end

  attr(:state, :map, required: true)
  attr(:metric, :atom, required: true)
  attr(:label, :string, required: true)
  attr(:numbers, :map, required: true)

  defp tile(assigns) do
    assigns = assign(assigns, :selected, assigns.metric == assigns.state.metric)

    ~H"""
    <.link
      patch={if @selected, do: UsageState.path(@state), else: tile_path(@state, @metric)}
      replace={@selected}
      id={"usage-tile-#{@metric}"}
      aria-current={if @selected, do: "true"}
      class={
        "block shadow rounded-lg p-4 transition ring-inset bg-white " <>
          if(@selected, do: "ring-2 ring-urge-500", else: "hover:ring-2 hover:ring-gray-300")
      }
    >
      <span class="block text-sm font-medium text-gray-600"><%= @label %></span>
      <span class="flex items-end justify-between gap-2 mt-1">
        <span class="text-3xl font-medium tracking-tight tabular-nums text-gray-900">
          <%= Formatter.format_number(@numbers.current) %>
        </span>
        <.sparkline
          values={@numbers.buckets}
          width={84}
          color={if @selected, do: "#2563eb", else: "#9ca3af"}
          class="hidden sm:block mb-1.5"
        />
      </span>
      <span class="flex flex-wrap items-center gap-x-2 gap-y-1 mt-2 text-xs text-gray-600">
        <.change_chip current={@numbers.current} prior={@numbers.prior} />
        <span class="tabular-nums">
          from <%= Formatter.format_number(@numbers.prior) %>
        </span>
      </span>
    </.link>
    """
  end

  def render(%{state: nil} = assigns) do
    ~H"""
    <div><.loading /></div>
    """
  end

  def render(assigns) do
    assigns =
      assigns
      |> assign(:tiles, @tiles)
      |> assign(:views, @views)
      |> assign(:splits, @split_labels)
      |> assign(:row_heading, @row_headings[assigns.state.split])
      |> assign(
        :visible,
        if(assigns.show_all, do: assigns.rows, else: Enum.take(assigns.rows, @rows_shown))
      )
      |> assign(:hidden_count, length(assigns.rows) - @rows_shown)

    ~H"""
    <section
      class="flex flex-col gap-5"
      aria-label="Usage"
      phx-window-keydown="close_menu"
      phx-key="Escape"
      phx-target={@myself}
    >
      <div class="flex flex-col gap-3">
        <div class="relative flex flex-wrap items-center gap-x-4 gap-y-3">
          <.range_picker state={@state} path={&UsageState.path/1} />
          <div
            class="sm:relative sm:ml-auto"
            phx-click-away={if @menu == "views", do: "close_menu"}
            phx-target={@myself}
          >
            <button
              type="button"
              class="base-button !py-1.5"
              phx-click="open_menu"
              phx-value-menu="views"
              phx-target={@myself}
              aria-expanded={to_string(@menu == "views")}
            >
              Views <Heroicons.chevron_down mini class="h-4 w-4 ml-1 text-gray-500" />
            </button>
            <div
              :if={@menu == "views"}
              id="usage-views"
              class="absolute top-full left-0 sm:left-auto sm:right-0 mt-2 w-80 max-w-[calc(100vw-2rem)] bg-white rounded-lg shadow-lg ring-1 ring-black/5 p-1.5 z-30"
            >
              <%= for {name, description, changes} <- @views do %>
                <.link
                  patch={view_path(changes)}
                  class="block rounded-md px-3 py-2 text-sm hover:bg-gray-100 transition"
                >
                  <span class="block font-medium text-gray-900"><%= name %></span>
                  <span class="block text-gray-600"><%= description %></span>
                </.link>
              <% end %>
            </div>
          </div>
        </div>

        <.custom_dates state={@state} target={@myself} />

        <div class="flex flex-wrap items-center gap-2">
          <div
            class="relative"
            phx-click-away={if @menu == "filter", do: "close_menu"}
            phx-target={@myself}
          >
            <button
              type="button"
              phx-click="open_menu"
              phx-value-menu="filter"
              phx-target={@myself}
              aria-expanded={to_string(@menu == "filter")}
              class="inline-flex items-center gap-1.5 rounded-full border border-dashed border-gray-400 bg-white px-3 py-1.5 text-sm font-medium text-gray-700 hover:border-urge-500 hover:text-urge-600 transition"
            >
              <Heroicons.plus mini class="h-4 w-4" /> Filter
            </button>
            <div
              :if={@menu == "filter"}
              id="usage-filters"
              class="absolute left-0 mt-2 w-80 max-w-[calc(100vw-2rem)] bg-white rounded-lg shadow-lg ring-1 ring-black/5 z-30"
            >
              <form
                phx-change="search"
                phx-submit="search"
                phx-target={@myself}
                class="p-3 border-b border-gray-200"
              >
                <input
                  type="search"
                  id="usage-filter-search"
                  name="search"
                  value={@search}
                  autocomplete="off"
                  placeholder="Search projects, people…"
                  aria-label="Search filters"
                  phx-debounce="150"
                  phx-mounted={JS.focus()}
                  class="input-core w-full border"
                />
              </form>
              <div class="max-h-80 overflow-y-auto p-2">
                <p :if={@options == []} class="px-2 py-3 text-sm text-gray-600">No matches.</p>
                <%= for {dim, heading, options} <- @options do %>
                  <div role="group" aria-label={heading} class="mb-2">
                    <p class="px-2 py-1 text-xs font-medium text-gray-500"><%= heading %></p>
                    <%= for {value, label} <- options do %>
                      <button
                        type="button"
                        role="checkbox"
                        aria-checked={to_string(value in (@state.filters[dim] || []))}
                        phx-click="toggle_filter"
                        phx-value-dim={dim}
                        phx-value-option={value}
                        phx-target={@myself}
                        class="flex items-center gap-2.5 w-full text-left px-2 py-1.5 rounded hover:bg-gray-100 text-sm text-gray-900"
                      >
                        <.checkmark checked={value in (@state.filters[dim] || [])} />
                        <span class="truncate"><%= label %></span>
                      </button>
                    <% end %>
                  </div>
                <% end %>
              </div>
            </div>
          </div>

          <%= for {dim, _values} = filter <- @state.filters do %>
            <span class="inline-flex items-center rounded-full bg-urge-100 text-urge-800 text-sm font-medium pl-3 pr-1 py-0.5">
              <%= chip_label(filter, @project_names) %>
              <.link
                patch={UsageState.path(without_filter(@state, dim))}
                aria-label={"Remove filter: " <> chip_label(filter, @project_names)}
                class="ml-1 h-7 w-7 rounded-full hover:bg-urge-200 transition flex items-center justify-center"
              >
                <Heroicons.x_mark mini class="h-4 w-4" />
              </.link>
            </span>
          <% end %>
          <.link
            :if={map_size(@state.filters) > 1}
            patch={UsageState.path(UsageState.change(@state, filters: %{}))}
            class="text-button text-sm px-1.5 py-1"
          >
            Clear all
          </.link>
          <%= case @state.filters do %>
            <% %{person: [username]} -> %>
              <.link
                navigate={UsageState.person_path(@state, username)}
                class="text-button text-sm px-1.5 py-1"
              >
                About <%= username %> &rarr;
              </.link>
            <% %{project: [id]} when is_map_key(@project_names, id) -> %>
              <.link
                navigate={UsageState.project_path(@state, id)}
                class="text-button text-sm px-1.5 py-1"
              >
                About <%= @project_names[id] %> &rarr;
              </.link>
            <% _ -> %>
          <% end %>

          <div class="ml-auto">
            <.toggle
              checked={@state.include_api}
              path={UsageState.path(%{@state | include_api: not @state.include_api})}
            >
              Include API activity
            </.toggle>
          </div>
        </div>
      </div>

      <div class="grid grid-cols-2 xl:grid-cols-4 gap-3">
        <.tile
          :for={{metric, label} <- @tiles}
          state={@state}
          metric={metric}
          label={label}
          numbers={@summary[metric]}
        />
      </div>

      <div
        id="usage-explorer"
        phx-hook="UsageChart"
        data-chart={@chart}
        class="bg-white shadow rounded-lg divide-y divide-gray-200"
      >
        <div class="py-4 px-5 flex flex-wrap items-center gap-x-6 gap-y-3">
          <form
            id="usage-question"
            phx-change="ask"
            phx-submit="ask"
            phx-target={@myself}
            class="ts-ignore flex flex-wrap items-center gap-2 text-sm text-gray-600"
          >
            <label for="usage-metric">Show</label>
            <select
              id="usage-metric"
              name="metric"
              class="rounded-full border-gray-300 bg-neutral-100 hover:bg-neutral-200 transition text-sm font-medium text-gray-900 py-1.5 pl-3.5 pr-9 focus:ring-urge-500 focus:border-urge-500 cursor-pointer"
            >
              <%= for metric <- Query.metrics() do %>
                <option value={metric} selected={metric == @state.metric}>
                  <%= metric_label(metric) %>
                </option>
              <% end %>
            </select>
            <label for="usage-split">by</label>
            <select
              id="usage-split"
              name="split"
              disabled={UsageState.splits_for(@state.metric) == [:total]}
              class="rounded-full border-gray-300 bg-neutral-100 hover:bg-neutral-200 transition text-sm font-medium text-gray-900 py-1.5 pl-3.5 pr-9 focus:ring-urge-500 focus:border-urge-500 cursor-pointer disabled:cursor-default disabled:opacity-60"
            >
              <%= for {split, label} <- @splits, split in UsageState.splits_for(@state.metric) do %>
                <option value={split} selected={split == @state.split}><%= label %></option>
              <% end %>
            </select>
            <.link
              :if={@undo != []}
              patch={UsageState.path(hd(@undo))}
              class="text-button inline-flex items-center gap-1 ml-1 px-1.5 py-1"
            >
              <Heroicons.arrow_uturn_left mini class="h-4 w-4" /> Undo
            </.link>
          </form>
          <div class="flex items-center gap-3 sm:ml-auto">
            <span
              id="usage-total"
              class="text-2xl font-medium tabular-nums tracking-tight text-gray-900"
              aria-live="polite"
            >
              <%= Formatter.format_number(@total.current) %>
            </span>
            <.change_chip current={@total.current} prior={@total.prior} />
          </div>
        </div>

        <div class="pt-3 pb-3 px-5">
          <div class="flex flex-wrap items-center justify-between gap-x-4 mb-2 text-sm text-gray-600">
            <p><%= hint(assigns) %></p>
            <.toggle
              checked={@state.compare}
              path={UsageState.path(%{@state | compare: not @state.compare})}
            >
              <svg width="22" height="8" aria-hidden="true">
                <path d="M0 4h22" stroke="#6b7280" stroke-width="2" stroke-dasharray="4 3" />
              </svg>
              Previous period
            </.toggle>
          </div>
          <.chart id="usage-explorer-plot" />
        </div>

        <div :if={@rows != []}>
          <table class="w-full text-sm">
            <thead class="text-gray-600">
              <tr class="border-b border-gray-200">
                <.heading
                  state={@state}
                  column={:label}
                  label={@row_heading}
                  class="text-left pl-5 pr-2"
                />
                <th scope="col" class="hidden md:table-cell font-medium text-left px-2">Trend</th>
                <.heading state={@state} column={:current} label="Count" />
                <th
                  :if={@stacked}
                  scope="col"
                  class="hidden sm:table-cell font-medium text-right px-2"
                >
                  Share
                </th>
                <.heading
                  state={@state}
                  column={:prior}
                  label="Previous"
                  class="hidden sm:table-cell text-right px-2"
                />
                <.heading state={@state} column={:change} label="Change" class="text-right pl-2 pr-5" />
              </tr>
            </thead>
            <tbody class="divide-y divide-gray-100">
              <%= for row <- @visible do %>
                <tr
                  id={"usage-row-#{row.key}"}
                  data-usage-row={row.key}
                  class="group relative transition"
                >
                  <td class="pl-5 pr-2 py-2.5">
                    <span class="flex items-center gap-2.5 min-w-0">
                      <span
                        :if={@stacked}
                        class="h-3 w-3 rounded-sm shrink-0"
                        style={"background-color: #{row.color}"}
                      >
                      </span>
                      <%= if row.drill do %>
                        <.link
                          patch={UsageState.path(row.drill)}
                          class="font-medium text-gray-900 group-hover:text-urge-600 word-breaks after:absolute after:inset-0"
                        >
                          <%= row.label %>
                        </.link>
                      <% else %>
                        <span class="font-medium text-gray-900 word-breaks"><%= row.label %></span>
                      <% end %>
                    </span>
                  </td>
                  <td class="hidden md:table-cell px-2">
                    <.sparkline
                      values={row.buckets}
                      color={if @stacked, do: row.color, else: "#2a78d6"}
                    />
                  </td>
                  <td class="px-2 text-right tabular-nums font-medium text-gray-900">
                    <%= Formatter.format_number(row.current) %>
                  </td>
                  <td :if={@stacked} class="hidden sm:table-cell px-2">
                    <span class="flex items-center justify-end gap-2 tabular-nums text-gray-700">
                      <span class="hidden md:block w-20 h-1.5 rounded-full bg-gray-100 overflow-hidden">
                        <span
                          class="block h-full rounded-full bg-urge-400"
                          style={"width: #{share(assigns, row)}%"}
                        >
                        </span>
                      </span>
                      <span class="w-9 text-right"><%= share(assigns, row) %>%</span>
                    </span>
                  </td>
                  <td class="hidden sm:table-cell px-2 text-right tabular-nums text-gray-600">
                    <%= Formatter.format_number(row.prior) %>
                  </td>
                  <td class="pl-2 pr-5 text-right">
                    <.change_chip current={row.current} prior={row.prior} />
                  </td>
                </tr>
              <% end %>
            </tbody>
          </table>
          <div :if={@hidden_count > 0} class="border-t border-gray-100 px-5 py-2.5">
            <button
              type="button"
              phx-click="show_all"
              phx-target={@myself}
              class="text-button text-sm py-1"
            >
              <%= if @show_all, do: "Show fewer", else: "Show all #{length(@rows)}" %>
            </button>
          </div>
          <p
            :if={@state.metric == :active and @state.split in [:project, :activity, :role]}
            class="border-t border-gray-100 px-5 py-3 text-sm text-gray-600"
          >
            Someone active in two rows appears in both, but counts once in the total.
          </p>
        </div>
      </div>
      <p class="text-sm text-gray-500">
        Days are UTC. Updates posted by the Atlos bot aren't counted.
      </p>
    </section>
    """
  end
end
