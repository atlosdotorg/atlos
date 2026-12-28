defmodule PlatformWeb.AdminlandLive.UsageProjectLive do
  @moduledoc """
  One project's usage page: its activity over time, its incidents by status,
  and its members, least recently active first.
  """
  use PlatformWeb, :live_component

  import PlatformWeb.AdminlandLive.UsageComponents

  alias Platform.Material
  alias Platform.Projects
  alias Platform.Statistics
  alias Platform.Statistics.Query
  alias PlatformWeb.AdminlandLive.UsageState

  def update(assigns, socket) do
    project = Projects.get_project!(assigns.params["id"])
    socket = socket |> assign(assigns) |> assign(:project, project)

    if connected?(socket), do: {:ok, load(socket)}, else: {:ok, assign(socket, :state, nil)}
  end

  defp load(%{assigns: %{params: params, project: project}} = socket) do
    # The rest of the URL's state is for the main usage page
    state =
      UsageState.parse(Map.take(params, ~w(range from to api)))
      |> UsageState.change(filters: %{project: [project.id]})

    query = UsageState.to_query(state)
    %{metrics: summary, rows: rows} = Statistics.answer(query)

    {_rows, series, _colors} =
      rows
      |> Enum.sort_by(&{-&1.current, &1.key})
      |> Enum.map(&Map.put(&1, :label, activity_label(&1.key)))
      |> paint(:activity, %{})

    socket
    |> assign(:state, state)
    |> assign(:summary, summary)
    |> assign(:series, series)
    |> assign(:chart, chart_data(query, series, summary.contributions))
    |> assign(:unit, bucket_noun(Query.window(query).bucket_days))
    |> assign(:members, Statistics.project_members(project.id, query))
    |> assign(:status_overview, Material.status_overview_statistics(project_id: project.id))
  end

  def handle_event("dates", params, socket) do
    path = &UsageState.project_path(&1, socket.assigns.project.id)
    {:noreply, push_dates(socket, params, path)}
  end

  def render(%{state: nil} = assigns) do
    ~H"""
    <div><.loading /></div>
    """
  end

  def render(assigns) do
    assigns = assign(assigns, :path, &UsageState.project_path(&1, assigns.project.id))

    ~H"""
    <section>
      <div class="flex flex-col gap-8">
        <div class="flex flex-col gap-4">
          <.link
            patch={UsageState.path(@state)}
            class="text-sm text-neutral-600 hover:text-urge-600 transition flex items-center gap-1 self-start"
          >
            <Heroicons.arrow_left mini class="h-4 w-4" /> Explore <%= @project.name %>
          </.link>
          <div class="flex items-center gap-3">
            <span
              class="h-4 w-4 rounded-full shrink-0"
              style={"background-color: #{@project.color || "#60a5fa"}"}
            >
            </span>
            <h2 class="text-2xl font-medium text-gray-900"><%= @project.name %></h2>
            <span class="chip ~neutral uppercase"><%= @project.code %></span>
            <span :if={not @project.active} class="chip ~critical @high">Archived</span>
          </div>
          <div class="flex flex-wrap items-center justify-between gap-3">
            <.range_picker state={@state} path={@path} />
            <.toggle
              checked={@state.include_api}
              path={@path.(%{@state | include_api: not @state.include_api})}
            >
              Include API activity
            </.toggle>
          </div>
          <.custom_dates state={@state} target={@myself} />
        </div>

        <.card>
          <:header>
            <p class="sec-head">Overview</p>
            <p class="sec-subhead">
              Compared with the same length of time before. Days are UTC.
            </p>
          </:header>
          <dl class="mx-auto grid grid-cols-1 gap-px bg-gray-900/5 sm:grid-cols-3 -m-5">
            <.stat_tile label="Contributions" metric={@summary.contributions} />
            <.stat_tile label="Active people" metric={@summary.active} />
            <.stat_tile label="New incidents" metric={@summary.incidents} />
          </dl>
        </.card>

        <.card>
          <:header>
            <p class="sec-head">Activity over time</p>
            <p class="sec-subhead">
              Contributions per <%= @unit %>, by kind of activity. The dashed line is the previous period.
            </p>
          </:header>
          <.activity_chart id="usage-project-chart" chart={@chart} series={@series} />
        </.card>

        <.card>
          <:header>
            <p class="sec-head">Incidents by status</p>
            <p class="sec-subhead">All incidents in this project, regardless of time range.</p>
          </:header>
          <%= if Enum.empty?(@status_overview) do %>
            <p class="text-sm text-gray-500">This project has no incidents.</p>
          <% else %>
            <div class="flex flex-wrap gap-2">
              <%= for {status, count} <- Enum.sort_by(@status_overview, &elem(&1, 1), :desc) do %>
                <span class="chip ~neutral flex items-center gap-1.5">
                  <%= status %>
                  <span class="font-semibold tabular-nums">
                    <%= Formatter.format_number(count) %>
                  </span>
                </span>
              <% end %>
            </div>
          <% end %>
        </.card>

        <.card>
          <:header>
            <div class="flex items-center gap-2">
              <span class="flex items-center justify-center h-7 w-7 rounded-md bg-urge-50 text-urge-600">
                <Heroicons.users mini class="h-4 w-4" />
              </span>
              <p class="sec-head">Members</p>
              <span class="chip ~neutral"><%= length(@members) %></span>
            </div>
            <p class="sec-subhead">
              Least recently active first, so the people most likely to need attention surface at the top. Contribution counts include only activity within this project.
            </p>
          </:header>
          <%= if Enum.empty?(@members) do %>
            <p class="text-sm text-gray-500">This project has no members.</p>
          <% else %>
            <div class="overflow-x-auto">
              <table class="min-w-full divide-y divide-gray-200 text-sm">
                <thead>
                  <tr class="text-left text-xs text-gray-500 uppercase tracking-wide">
                    <th class="py-2 pr-4 font-medium">Member</th>
                    <th class="py-2 pr-4 font-medium">Role</th>
                    <th class="py-2 pr-4 font-medium text-right">This period</th>
                    <th class="py-2 pr-4 font-medium text-right">Lifetime</th>
                    <th class="py-2 font-medium text-right">Last active</th>
                  </tr>
                </thead>
                <tbody class="divide-y divide-gray-100">
                  <%= for rollup <- @members do %>
                    <tr>
                      <td class="py-2.5 pr-4">
                        <.link
                          navigate={UsageState.person_path(@state, rollup.user.username)}
                          class="flex items-center gap-2 font-medium text-gray-900 hover:text-urge-600 transition"
                        >
                          <img
                            class="h-6 w-6 rounded-full ring-1 ring-neutral-200"
                            src={Platform.Accounts.get_profile_photo_path(rollup.user)}
                            alt={"Profile photo for #{rollup.user.username}"}
                          />
                          <%= rollup.user.username %>
                        </.link>
                      </td>
                      <td class="py-2.5 pr-4">
                        <span class="chip ~neutral"><%= role_label(rollup.membership.role) %></span>
                      </td>
                      <td class="py-2.5 pr-4 text-right tabular-nums">
                        <span class="flex items-center gap-2 justify-end">
                          <.change_chip current={rollup.current} prior={rollup.prior} />
                          <%= Formatter.format_number(rollup.current) %>
                        </span>
                      </td>
                      <td class="py-2.5 pr-4 text-right tabular-nums">
                        <%= Formatter.format_number(rollup.lifetime) %>
                      </td>
                      <td class="py-2.5 text-right text-gray-500">
                        <.rel_time time={rollup.last_active_at} />
                      </td>
                    </tr>
                  <% end %>
                </tbody>
              </table>
            </div>
          <% end %>
        </.card>
      </div>
    </section>
    """
  end
end
