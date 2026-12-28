defmodule PlatformWeb.ProjectsLive.Show do
  use PlatformWeb, :live_view

  import PlatformWeb.ExportHelpers

  alias PlatformWeb.Errors.NotFound
  alias Platform.Exports
  alias Platform.Material.MediaSearch
  alias Platform.Projects
  alias Platform.Material
  alias Platform.Permissions

  def mount(_params, _session, socket) do
    {:ok, subscribe_to_exports(socket)}
  end

  def handle_params(%{"id" => id}, _uri, socket) do
    project = Projects.get_project!(id)

    if !Permissions.can_view_project?(socket.assigns.current_user, project) do
      raise NotFound, "Not found"
    end

    if socket.assigns.live_action == :manage and
         !Permissions.can_edit_project_metadata?(socket.assigns.current_user, project) do
      raise NotFound, "Not found"
    end

    {query, _} = MediaSearch.search_query(MediaSearch.changeset(%{"project_id" => id}))
    query = MediaSearch.filter_viewable(query, socket.assigns.current_user)

    membership =
      Platform.Projects.get_project_membership_by_user_and_project(
        socket.assigns.current_user,
        project
      )

    if socket.assigns.current_user.active_project_membership_id !=
         membership.id do
      Platform.Accounts.update_user_preferences(socket.assigns.current_user, %{
        active_project_membership_id: membership.id
      })
    end

    {:noreply,
     socket
     |> assign(:title, project.name)
     |> assign(:project, project)
     |> assign(:active_project, project)
     |> assign(:membership, membership)
     |> assign_exports()
     |> assign(
       :map_points,
       # The map needs JavaScript, so we don't load the incidents until we're connected
       if(socket.assigns.live_action == :map and connected?(socket),
         do: query |> Material.query_media_map_data() |> PlatformWeb.MapData.to_points()
       )
     )
     |> assign(:full_width, true)
     |> assign(
       :status_statistics,
       if(socket.assigns.live_action == :overview,
         do:
           Material.status_overview_statistics(
             project_id: project.id,
             for_user: socket.assigns.current_user
           )
       )
     )}
  end

  defp assign_exports(socket) do
    exports =
      if socket.assigns.live_action == :edit,
        do:
          Exports.current_project_exports(socket.assigns.current_user, socket.assigns.project.id),
        else: %{}

    assign(socket, :exports, exports)
  end

  def handle_event("request_export", %{"type" => type}, socket) do
    type = if type == "full", do: :full, else: :csv
    params = %{"project_id" => socket.assigns.project.id}

    {:noreply, socket |> request_export(type, params) |> assign_exports()}
  end

  def handle_info({:project_saved, project}, socket) do
    {:noreply, socket |> put_flash(:info, "Changes saved.") |> assign(:project, project)}
  end

  def handle_info({:export_updated, export}, socket) do
    {:noreply,
     socket |> tell_if_failed(export) |> handle_export_update(export) |> assign_exports()}
  end

  # If the user came back to this page, it isn't waiting for the export, but still shows its progress
  defp tell_if_failed(socket, export) do
    shown? = Enum.any?(socket.assigns.exports, fn {_type, shown} -> shown.id == export.id end)

    if export.status == :failed and shown?,
      do: put_flash(socket, :error, "We couldn't prepare your export. Please try again."),
      else: socket
  end

  def render(assigns) do
    ~H"""
    <div>
      <div class="mb-8 pt-6 shadow-sm border-b bg-white overflow-hidden max-w-full relative z-[1000]">
        <.project_archived_banner :if={not @project.active} class="-mt-6 mb-6" />
        <article class="w-full h-full xl:max-w-screen-xl md:mx-auto px-4">
          <div class="pt-4 w-full flex flex-col md:flex-row md:justify-between gap-4">
            <div>
              <p class="text-neutral-500 text-sm font-base flex items-center gap-2">
                Project
              </p>
              <h1 class="text-3xl font-semibold heading">
                <div class="inline-flex items-center">
                  <%= @project.name %>
                  <span style={"color: #{@project.color}"}>
                    <svg
                      xmlns="http://www.w3.org/2000/svg"
                      viewBox="0 0 20 20"
                      fill="currentColor"
                      class="w-5 h-5 ml-1"
                    >
                      <circle cx="10" cy="10" r="8" />
                    </svg>
                  </span>
                </div>
              </h1>
              <div class="text-neutral-500 prose mt-6 leading-snug">
                <%= @project.description |> Platform.Utils.render_markdown() |> raw() %>
              </div>
            </div>
            <div class="flex self-start mt-4 gap-2 flex-wrap" x-data>
              <.link
                navigate={
                  Routes.live_path(@socket, PlatformWeb.MediaLive.Index, %{
                    project_id: @project.id,
                    display: :cards
                  })
                }
                class="base-button"
              >
                <Heroicons.rectangle_stack mini class="-ml-0.5 mr-2 h-5 w-5 text-neutral-400" />
                <span>Incidents</span>
              </.link>
              <%= if Permissions.can_add_media_to_project?(@current_user, @project) do %>
                <button
                  type="button"
                  x-on:click="window.openNewIncidentDialog"
                  class="button ~urge @high"
                >
                  <Heroicons.plus mini class="-ml-0.5 mr-2 text-urge-200 h-5 w-5" /> New Incident
                </button>
              <% end %>
            </div>
          </div>
          <nav class="flex space-x-8 mt-8 overflow-x-auto" aria-label="Tabs">
            <% inactive_classes =
              "transition-all border-transparent text-gray-500 hover:text-gray-700 hover:border-gray-300 group inline-flex items-center py-4 px-1 border-b-2 font-medium text-sm" %>
            <% active_classes =
              "transition-all border-urge-500 text-urge-600 group inline-flex items-center py-4 px-1 border-b-2 font-medium text-sm" %>

            <.link
              navigate={"/projects/#{@project.id}"}
              class={if @live_action == :overview, do: active_classes, else: inactive_classes}
            >
              <Heroicons.chart_bar mini class="opacity-75 -ml-0.5 mr-2 h-5 w-5" />
              <span>Overview</span>
            </.link>

            <.link
              navigate={"/projects/#{@project.id}/map"}
              class={if @live_action == :map, do: active_classes, else: inactive_classes}
            >
              <Heroicons.map mini class="opacity-75 -ml-0.5 mr-2 h-5 w-5" />
              <span>Map</span>
            </.link>

            <.link
              navigate={"/projects/#{@project.id}/queue"}
              class={if @live_action == :queue, do: active_classes, else: inactive_classes}
            >
              <Heroicons.queue_list mini class="opacity-75 -ml-0.5 mr-2 h-5 w-5" />
              <span>Queue</span>
            </.link>

            <%= if Permissions.can_edit_project_metadata?(assigns.current_user, assigns.project) or Permissions.can_change_project_active_status?(assigns.current_user, assigns.project) do %>
              <.link
                navigate={"/projects/#{@project.id}/edit"}
                class={if @live_action == :edit, do: active_classes, else: inactive_classes}
              >
                <Heroicons.cog_6_tooth mini class="opacity-75 -ml-0.5 mr-2 h-5 w-5" />
                <span>Manage</span>
              </.link>
            <% end %>

            <%= if feature_available?(:project_access_controls) do %>
              <.link
                navigate={"/projects/#{@project.id}/access"}
                class={if @live_action == :access, do: active_classes, else: inactive_classes}
              >
                <Heroicons.user_circle mini class="opacity-75 -ml-0.5 mr-2 h-5 w-5" />
                <span>Access</span>
              </.link>
            <% end %>

            <%= if Permissions.can_view_project_deleted_media?(@current_user, @project) do %>
              <.link
                navigate={"/projects/#{@project.id}/deleted"}
                class={if @live_action == :deleted, do: active_classes, else: inactive_classes}
              >
                <Heroicons.trash mini class="opacity-75 -ml-0.5 mr-2 h-5 w-5" />
                <span>Deleted</span>
              </.link>
            <% end %>
          </nav>
        </article>
      </div>
      <article class="w-full xl:max-w-screen-xl md:mx-auto px-4">
        <%= if @live_action == :overview do %>
          <section class="flex flex-col-reverse h-full lg:flex-row gap-8 max-w-full md:divide-x">
            <div class="lg:w-2/3">
              <.live_component
                :if={@membership.role != :data_only_viewer}
                module={PlatformWeb.UpdatesLive.PaginatedMediaUpdateFeed}
                current_user={@current_user}
                restrict_to_project_id={@project.id}
                id="project-updates-feed"
              />
              <div :if={@membership.role == :data_only_viewer} class="text-center mt-8">
                <Heroicons.chart_pie class="mx-auto h-12 w-12 text-gray-400" />
                <h3 class="mt-2 text-sm font-medium text-gray-900">You're a data-only viewer.</h3>
                <p class="mt-1 text-sm text-gray-500 max-w-prose mx-auto">
                  This is where we typically show recent updates to the project, but because you're a data-only viewer, this information is not available.
                </p>
                <p class="mt-1 text-sm text-gray-500">
                  <.link
                    navigate={
                      Routes.live_path(@socket, PlatformWeb.MediaLive.Index, %{
                        project_id: @project.id,
                        display: :cards
                      })
                    }
                    class="button ~urge @high mt-4"
                  >
                    <span>View Project Data</span>
                  </.link>
                </p>
              </div>
            </div>
            <div class="lg:w-1/3 w-full top-0 sticky min-h-0 md:pl-8">
              <div>
                <dl class="grid w-full grid-cols-1 sm:grid-cols-3 lg:grid-cols-1 gap-4">
                  <%= if Enum.empty?(@status_statistics) do %>
                    <div class="text-center mt-8">
                      <Heroicons.chart_pie class="mx-auto h-12 w-12 text-gray-400" />
                      <h3 class="mt-2 text-sm font-medium text-gray-900">No data to display</h3>
                      <p class="mt-1 text-sm text-gray-500">Get started by creating an incident</p>
                    </div>
                  <% else %>
                    <%= for {status, count} <- @status_statistics |> Enum.sort_by(fn {status, _count} -> Enum.find_index(["To Do", "In Progress", "Help Needed", "Ready for Review", "Completed", "Cancelled"], fn x -> x == status end) || -1 end) do %>
                      <% status_color = Platform.Material.Attribute.attr_color(:status, status) %>
                      <.link
                        navigate={
                          Routes.live_path(@socket, PlatformWeb.MediaLive.Index, %{
                            attr_status: [status],
                            project_id: @project.id,
                            display: :cards
                          })
                        }
                        class="relative overflow-hidden rounded-lg group p-2 hover:bg-neutral-100 transition"
                      >
                        <dt>
                          <div class={"absolute rounded-md p-3 mt-[2px] section @high opacity-50 " <> status_color}>
                            <.attribute_icon name={:status} value={status} />
                          </div>
                          <p class="ml-16 truncate text-sm font-medium text-gray-500">
                            <%= status %>
                          </p>
                        </dt>
                        <dd class="ml-16 flex items-baseline">
                          <p class="text-2xl font-medium text-gray-900">
                            <%= count |> Formatter.format_number() %>
                          </p>
                        </dd>
                      </.link>
                    <% end %>
                    <.link href={"/projects/#{@project.id}/queue"} class="text-button p-2">
                      View in queue &rarr;
                    </.link>
                  <% end %>
                </dl>
              </div>
            </div>
          </section>
        <% end %>
        <%= if @live_action == :map do %>
          <div class="w-full h-full">
            <.map_events points={@map_points} />
          </div>
        <% end %>
        <%= if @live_action == :queue do %>
          <.live_component
            module={PlatformWeb.MediaLive.GroupedMediaList}
            id="project-queue"
            current_user={@current_user}
            params={%{"project_id" => @project.id}}
          />
        <% end %>
        <%= if @live_action == :edit do %>
          <.live_component
            module={PlatformWeb.ProjectsLive.EditComponent}
            id="edit-project"
            current_user={@current_user}
            project={@project}
          />
          <%= if Permissions.can_bulk_upload_media_to_project?(@current_user, @project) do %>
            <hr />
            <.live_component
              module={PlatformWeb.ProjectsLive.BulkUploadLive}
              id="bulk-upload"
              current_user={@current_user}
              project={@project}
            />
          <% end %>
          <hr />
          <.live_component
            module={PlatformWeb.ProjectsLive.ExportComponent}
            id="export"
            current_user={@current_user}
            project={@project}
            exports={@exports}
          />
        <% end %>
        <%= if @live_action == :access and feature_available?(:project_access_controls) do %>
          <.live_component
            module={PlatformWeb.ProjectsLive.MembersComponent}
            id="project-members"
            current_user={@current_user}
            project={@project}
          />

          <%= if Permissions.can_edit_project_members?(@current_user, @project) do %>
            <.live_component
              module={PlatformWeb.ProjectsLive.InvitesComponent}
              id="project-invites"
              current_user={@current_user}
              project={@project}
            />
          <% end %>

          <%= if Permissions.can_edit_project_api_tokens?(@current_user, @project) do %>
            <.live_component
              module={PlatformWeb.ProjectsLive.APITokensComponent}
              id="project-api-tokens"
              current_user={@current_user}
              project={@project}
            />
          <% end %>
          <%= if Platform.Billing.is_enabled?() and Permissions.can_edit_project_members?(@current_user, @project) and not Permissions.can_edit_project_api_tokens?(@current_user, @project) do %>
            <div>
              <div class="flex flex-col lg:flex-row gap-4 pt-8 w-full">
                <div class="mb-4 lg:w-[20rem] lg:mr-16">
                  <p class="sec-head text-xl">API Tokens</p>
                  <p class="sec-subhead">
                    Connect with external tools and manage your project's data via an API.
                  </p>
                </div>
                <section class="flex flex-col mb-8 grow">
                  <div class="text-center w-full bg-white border rounded-lg shadow py-8 px-8">
                    <Heroicons.code_bracket class="mx-auto h-8 w-8 text-gray-400" />
                    <h3 class="mt-2 text-sm font-medium text-gray-900">Upgrade to use the API</h3>
                    <p class="mt-1 text-sm text-gray-500 max-w-prose mx-auto">
                      The
                      <a
                        class="text-urge-600 font-medium"
                        href="https://docs.atlos.org/technical/api/"
                      >
                        Atlos API
                      </a>
                      is a powerful way to connect your investigations on Atlos to other tools.
                    </p>
                    <div class="mt-6">
                      <.link class="button ~urge @high" href="/settings#billing">
                        Upgrade my account
                      </.link>
                    </div>
                  </div>
                </section>
              </div>
            </div>
          <% end %>
          <.live_component
            module={PlatformWeb.ProjectLive.APIDoc}
            id="api-documentation_component"
            project={@project}
          />
        <% end %>
        <%= if @live_action == :deleted and Permissions.can_view_project_deleted_media?(@current_user, @project) do %>
          <.live_component
            module={PlatformWeb.MediaLive.PaginatedMediaList}
            id="deleted-media-list"
            current_user={@current_user}
            query_params={%{deleted: true, project_id: @project.id}}
          />
        <% end %>
      </article>
    </div>
    """
  end
end
