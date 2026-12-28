defmodule PlatformWeb.MediaLive.Index do
  alias Platform.Material.Media
  use PlatformWeb, :live_view
  import PlatformWeb.ExportHelpers
  alias Platform.Material
  alias Platform.Material.Attribute
  alias Platform.Permissions

  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(:title, "Incidents")
     |> subscribe_to_exports()}
  end

  defp handle_params_internal(params, socket) do
    changeset = Material.MediaSearch.changeset(params)

    display =
      Ecto.Changeset.get_field(
        changeset,
        :display,
        socket.assigns.current_user.active_incidents_tab
      )

    if not Enum.member?(["map", "cards", "table"], display) do
      raise PlatformWeb.Errors.NotFound, "Display type not found"
    end

    active_project = Platform.Projects.get_project(params["project_id"])

    membership =
      Platform.Projects.get_project_membership_by_user_and_project(
        socket.assigns.current_user,
        active_project
      )

    membership_id = if is_nil(membership), do: nil, else: membership.id

    # Update the user's prefered incident display, if necessary. The task must not refer to the socket:
    # that would copy all of the incidents on the page into its memory.
    current_user = socket.assigns.current_user

    Task.start(fn ->
      Platform.Accounts.update_user_preferences(current_user, %{
        active_incidents_tab: display,
        active_project_membership_id: membership_id,
        active_incidents_tab_params: params,
        active_incidents_tab_params_time: NaiveDateTime.utc_now()
      })
    end)

    # Pull cursor information from params. We used to use cursor-based pagination
    # but people didn't like it, so we're using page-based pagination now. Miles hasn't
    # removed the cursor code, so you can still use it if you want to.
    page =
      Ecto.Changeset.get_field(
        changeset,
        :page,
        1
      )
      |> max(1)

    search_keywords = [
      limit: 51,
      offset: (page - 1) * 51,
      hydrate: display != "map"
    ]

    results =
      search_media(
        socket,
        changeset,
        # Ideally we would put these params in search_media, but since this is map-specific logic, it'll only be called here (it's not possible to "load more" on the map)
        search_keywords
      )

    # Load the map data if in map view. The map needs JavaScript, so there's no point in loading (and
    # sending) every incident for the initial render, before we're connected.
    {map_points, nongeolocated_count} =
      if display == "map" and connected?(socket) do
        map_data = get_map_data(socket, changeset)
        points = PlatformWeb.MapData.to_points(map_data)
        {points, length(map_data) - length(points)}
      else
        {nil, 0}
      end

    socket
    |> assign(
      :changeset,
      changeset
    )
    |> assign(:map_points, map_points)
    |> assign(:nongeolocated_count, nongeolocated_count)
    |> assign(:display, display)
    |> assign(:full_width, display == "table")
    |> assign(:query_params, params)
    |> assign(:active_project, active_project)
    |> assign(:results, results)
    |> assign(:root_pid, self())
    |> assign(:page, page)
    |> assign(:editing, nil)
    |> assign(:media, results.entries)
    |> assign(:bulk_background_task, nil)
    |> assign(
      :user_projects,
      Platform.Projects.list_projects_for_user(socket.assigns.current_user)
    )
    |> assign_attributes(active_project)
    |> then(fn s ->
      if display == "table",
        do:
          assign(
            s,
            :source_cols,
            Enum.min([
              Enum.max(results.entries |> Enum.map(&length(&1.versions)), &>=/2, fn -> 0 end) -
                1,
              20
            ])
          ),
        else: s
    end)
  end

  def assign_attributes(socket, project) do
    attributes = Attribute.active_attributes(project: project) |> Enum.filter(&is_nil(&1.parent))

    groups =
      case project do
        nil -> [:core]
        _ -> project.attribute_groups
      end

    attributes_with_groups =
      Enum.map(attributes, fn a ->
        member_of = Enum.find(groups, &(not is_atom(&1) and Enum.member?(&1.member_ids, a.name)))

        group =
          cond do
            not is_nil(member_of) -> member_of
            is_atom(a.name) -> :core
            true -> :unassigned
          end

        {a, group}
      end)

    # Sort by group ordering, then attribute ordering
    attributes_with_groups =
      Enum.sort_by(attributes_with_groups, fn {_, g} ->
        {if(is_atom(g), do: -1, else: g.ordering)}
      end)

    socket
    |> assign(
      :attributes,
      attributes
    )
    |> assign(
      :attributes_with_groups,
      attributes_with_groups
    )
  end

  def handle_params(params, _uri, socket) do
    {:noreply, handle_params_internal(params, socket)}
  end

  defp assign_update_media(socket, media_id) do
    existing_media = Map.get(socket.assigns, :media, [])
    new_media = Material.get_media(media_id, for_user: socket.assigns.current_user)

    socket
    |> assign(
      :media,
      existing_media |> Enum.map(fn m -> if(m.id == media_id, do: new_media, else: m) end)
    )
  end

  defp search_media(socket, c, pagination_opts) do
    {query, pagination_options} =
      Material.MediaSearch.search_query(Material.Media, c, socket.assigns.current_user)

    query
    |> Material.MediaSearch.filter_viewable(socket.assigns.current_user)
    |> Material.query_media_paginated(
      Keyword.merge(Keyword.merge(pagination_options, pagination_opts),
        for_user: socket.assigns.current_user
      )
    )
  end

  defp get_map_data(socket, c) do
    {query, _pagination_options} =
      Material.MediaSearch.search_query(Material.Media, c, socket.assigns.current_user)

    query
    |> Material.MediaSearch.filter_viewable(socket.assigns.current_user)
    |> Material.query_media_map_data(for_user: socket.assigns.current_user)
  end

  defp apply_bulk_action(socket, selection, action, during_message, result_message) do
    main_process = self()

    # Only capture what we need: everything that the closures refer to is copied into the task of each
    # incident, and the socket holds all of the incidents on the page.
    current_user = socket.assigns.current_user
    changeset = socket.assigns.changeset
    visible_ids = Enum.map(socket.assigns.media, & &1.id)

    socket
    |> assign(:bulk_background_task_name, during_message)
    |> assign_async(:bulk_background_task, fn ->
      # Action should return :ok or :error
      media_ids =
        case Jason.decode(selection) do
          {:ok, %{"all" => true}} ->
            {query, _pagination_options} =
              Material.MediaSearch.search_query(
                Material.Media,
                changeset,
                current_user
              )

            query
            |> Material.MediaSearch.filter_viewable(current_user)
            |> Material.query_media_ids(for_user: current_user)

          {:ok, x} when is_list(x) ->
            Enum.filter(visible_ids, &Enum.member?(x, &1))

          _ ->
            []
        end

      if Enum.empty?(media_ids) do
        raise PlatformWeb.Errors.BadRequest, "No media selected"
      end

      results =
        Enum.to_list(
          Task.async_stream(
            media_ids,
            fn media_id ->
              try do
                # Loaded one at a time, right before it's changed, so that we work with current data
                media = Material.get_media_for_edit!(media_id)

                if Permissions.can_view_media?(current_user, media),
                  do: action.(media),
                  else: :error
              rescue
                _error ->
                  :error
              end
            end,
            max_concurrency: 10,
            timeout: 60 * 1000
          )
        )

      success_count = Enum.count(results, &(&1 == {:ok, :ok}))
      failure_count = Enum.count(results, &(&1 == {:ok, :error}))

      # Tell the main process to refresh the data
      send(main_process, {:refresh_data})

      {:ok,
       %{
         bulk_background_task: %{
           success_count: success_count,
           failure_count: failure_count,
           message: result_message
         }
       }}
    end)
  end

  def handle_event("bulk_apply_tag", %{"tag" => tag, "selection" => selection}, socket) do
    current_user = socket.assigns.current_user

    {:noreply,
     socket
     |> apply_bulk_action(
       selection,
       fn media ->
         case Material.add_tag_audited(media, tag, current_user) do
           {:ok, _} -> :ok
           {:error, _} -> :error
         end
       end,
       "Applying the tag #{tag}...",
       "Applied the tag #{tag}."
     )}
  end

  def handle_event("bulk_apply_status", %{"status" => status, "selection" => selection}, socket) do
    current_user = socket.assigns.current_user

    {:noreply,
     socket
     |> apply_bulk_action(
       selection,
       fn media ->
         if media.attr_status == status do
           :ok
         else
           case Platform.Material.update_media_attribute_audited(
                  media,
                  Platform.Material.Attribute.get_attribute(:status),
                  current_user,
                  %{"attr_status" => status}
                ) do
             {:ok, _} -> :ok
             {:error, _} -> :error
           end
         end
       end,
       "Setting status to #{status}...",
       "Status set to #{status}."
     )}
  end

  def handle_event(
        "bulk_copy_to_project",
        %{"project-id" => project_id, "selection" => selection},
        socket
      ) do
    project = Platform.Projects.get_project!(project_id)

    if not Platform.Permissions.can_add_media_to_project?(socket.assigns.current_user, project) do
      raise PlatformWeb.Errors.Unauthorized,
            "You don't have permission to add media to this project."
    end

    current_user = socket.assigns.current_user
    # What the auditor needs from the socket
    audit_context = %{assigns: Map.take(socket.assigns, [:current_user, :remote_ip])}

    {:noreply,
     socket
     |> apply_bulk_action(
       selection,
       fn media ->
         case Material.copy_media_to_project_audited(
                media,
                project,
                current_user
              ) do
           {:ok, new_media} ->
             Platform.Auditor.log(
               :media_copied,
               %{
                 source: media.slug,
                 destination: project.id,
                 destination_media_slug: new_media.slug
               },
               audit_context
             )

             :ok

           {:error, %Ecto.Changeset{} = _cs} ->
             :error
         end
       end,
       "Copying to #{project.name |> Platform.Utils.truncate()}...",
       "Copied into #{project.name |> Platform.Utils.truncate()}."
     )}
  end

  def handle_event("validate", params, socket) do
    handle_event("save", params, socket)
  end

  def handle_event("save", %{"search" => params}, socket) do
    # Also reset the pagination index, since we're doing a new search
    merged_params =
      params
      |> Map.delete("page")

    {:noreply,
     socket
     |> push_patch(to: Routes.live_path(socket, __MODULE__, merged_params), replace: true)}
  end

  def handle_event(
        "edit_attribute",
        %{"attribute" => attr_name, "media-id" => media_id} = _params,
        socket
      ) do
    media = Enum.find(socket.assigns.media, &(&1.id == media_id))

    if not is_nil(media) and
         Platform.Permissions.can_edit_media?(
           socket.assigns.current_user,
           media,
           Attribute.get_attribute(attr_name, project: media.project)
         ) do
      {:noreply,
       socket
       |> assign(
         :editing,
         {media, attr_name}
       )}
    else
      {:noreply,
       socket
       |> put_flash(
         :error,
         "You cannot edit this data on #{Media.slug_to_display(media)}."
       )}
    end
  end

  def handle_event("dismiss_bulk_background_task", _params, socket) do
    {:noreply, socket |> assign(:bulk_background_task, nil)}
  end

  def handle_event("request_export", _params, socket) do
    {:noreply, request_export_with_dialog(socket, :csv, socket.assigns.query_params)}
  end

  def handle_event("retry_export", _params, socket) do
    {:noreply, retry_export(socket)}
  end

  def handle_event("close_modal", _params, socket) do
    {:noreply, close_export_dialog(socket)}
  end

  def handle_info({:export_updated, export}, socket) do
    {:noreply, handle_export_update(socket, export)}
  end

  def handle_info(
        {:end_attribute_edit, updated_media},
        socket
      ) do
    if is_nil(updated_media) do
      {:noreply, socket |> assign(:editing, nil)}
    else
      {:noreply,
       socket
       |> assign(:editing, nil)
       |> assign_update_media(updated_media.id)
       |> put_flash(:info, "Your changes were applied successfully.")}
    end
  end

  def handle_info(
        {:refresh_data},
        socket
      ) do
    # A bulk action refreshes the data right before it completes. Keep showing its status: if we removed it
    # here, its result could arrive while the browser is still fading it out, and disappear along with it.
    {:noreply,
     socket.assigns.query_params
     |> handle_params_internal(socket)
     |> assign(:bulk_background_task, socket.assigns.bulk_background_task)}
  end
end
