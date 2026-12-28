defmodule PlatformWeb.ProjectsLive.PublishComponent do
  @moduledoc """
  Where a project's owner decides what goes on its public site, sees what stands
  in the way, and previews and downloads it. See `Platform.Publishing`.
  """

  use PlatformWeb, :live_component

  alias Platform.Auditor
  alias Platform.Material.Attribute
  alias Platform.Permissions
  alias Platform.Publishing
  alias Platform.Publishing.{Exporter, Settings}

  @max_header_size 10_000_000

  # Enough to see what there is; the search finds the rest
  @choices_shown 50

  # With more fields than this, groups start closed and there is a search
  @many_fields 12

  def update(assigns, socket) do
    if not Permissions.can_publish_project?(assigns.current_user, assigns.project) do
      raise PlatformWeb.Errors.Unauthorized, "Only project owners can publish"
    end

    {:ok,
     socket
     |> assign(assigns)
     |> assign_new(:choice_search, fn -> "" end)
     |> assign_new(:choices, fn -> nil end)
     |> assign_new(:own_statuses, fn -> own_statuses?(assigns.project) end)
     # The one row that is open for changing
     |> assign_new(:open, fn -> nil end)
     |> assign_new(:open_groups, fn -> [] end)
     |> assign_new(:groups_showing_empty, fn -> [] end)
     |> assign_new(:field_search, fn -> "" end)
     |> assign_new(:preview_size, fn -> "desktop" end)
     # Goes up with every saved change; `preview_show` is where on the site to see it
     |> assign_new(:preview_version, fn -> 0 end)
     |> assign_new(:preview_show, fn -> nil end)
     |> assign_new(:preview_field, fn -> nil end)
     |> assign(:field_groups, Publishing.list_field_groups(assigns.project))
     |> assign_new(:header_error, fn -> nil end)
     |> allow_header_upload()
     |> assign_changeset(Publishing.change_settings(assigns.project))
     |> assign_check()}
  end

  defp allow_header_upload(%{assigns: %{uploads: %{header: _}}} = socket), do: socket

  defp allow_header_upload(socket) do
    allow_upload(socket, :header,
      accept: ~w(.png .jpg .jpeg .webp .gif),
      max_entries: 1,
      max_file_size: @max_header_size,
      auto_upload: true,
      progress: &header_progress/3
    )
  end

  defp header_progress(:header, %{done?: false}, socket), do: {:noreply, socket}

  defp header_progress(:header, entry, socket) do
    %{project: project, current_user: user} = socket.assigns

    case consume_uploaded_entry(
           socket,
           entry,
           &{:ok, Publishing.save_header_image(project, &1.path, user)}
         ) do
      {:ok, project} -> socket |> assign(:header_error, nil) |> saved(project)
      {:error, _} -> {:noreply, assign(socket, :header_error, "This image couldn't be read.")}
    end
  end

  # "Completed incidents" is one choice on the page, and picking statuses another,
  # though both are saved as statuses
  defp own_statuses?(project) do
    settings = Publishing.get_settings(project)
    settings.incident_scope == :by_status and settings.statuses != ["Completed"]
  end

  defp assign_changeset(socket, changeset) do
    settings = Ecto.Changeset.apply_changes(changeset)

    socket
    |> assign(:changeset, changeset)
    |> assign(:settings, settings)
    |> then(fn socket ->
      if settings.incident_scope == :selected and is_nil(socket.assigns.choices) do
        choices = Publishing.list_choices(socket.assigns.project, socket.assigns.current_user)
        assign(socket, :choices, choices)
      else
        socket
      end
    end)
  end

  defp assign_check(socket) do
    %{project: project, current_user: user} = socket.assigns
    {:ok, check} = Publishing.check(project, Publishing.get_settings(project), user)
    assign(socket, :check, check)
  end

  # Every change is saved right away, so what is previewed and downloaded is
  # always what is on screen
  def handle_event("save", %{"_target" => ["settings", "_choice_search"]} = params, socket) do
    {:noreply, assign(socket, :choice_search, params["settings"]["_choice_search"])}
  end

  def handle_event("save", %{"_target" => ["settings", "_field_search"]} = params, socket) do
    {:noreply, assign(socket, :field_search, params["settings"]["_field_search"])}
  end

  def handle_event("save", %{"settings" => params} = event, socket) do
    socket = assign(socket, :preview_show, if(edits_intro?(event), do: "intro"))
    params = Map.drop(params, ["_choice_search", "_field_search"])

    case params["incident_scope"] do
      "completed" ->
        socket
        |> assign(:own_statuses, false)
        |> save(
          Map.merge(params, %{"incident_scope" => "by_status", "statuses" => ["Completed"]})
        )

      "by_status" ->
        socket |> assign(:own_statuses, true) |> save(params)

      _ ->
        save(socket, params)
    end
  end

  # The preview turns to the part of the site that the row is about
  def handle_event("open_row", %{"row" => row}, socket) do
    show =
      case row do
        "intro" -> "intro"
        "details" -> socket.assigns.check.first_slug
        # On every part of the site
        "header" -> socket.assigns.preview_show
        _ -> "map"
      end

    socket = socket |> open_row(row) |> assign(preview_show: show, preview_field: nil)

    if row == "intro" and not socket.assigns.settings.intro_enabled,
      do: save(socket, %{"intro_enabled" => true}),
      else: {:noreply, update(socket, :preview_version, &(&1 + 1))}
  end

  # What couldn't be saved is given up, because it would be out of sight
  def handle_event("close_row", _params, socket) do
    {:noreply,
     socket
     |> open_row(nil)
     |> assign_changeset(Publishing.change_settings(socket.assigns.project))}
  end

  # What was written stays, in case it's added again
  def handle_event("remove", %{"row" => "intro"}, socket) do
    socket
    |> open_row(nil)
    |> assign(:preview_show, nil)
    |> save(%{"intro_enabled" => false})
  end

  def handle_event("remove", %{"row" => "header"}, socket) do
    {:ok, project} =
      Publishing.remove_header_image(socket.assigns.project, socket.assigns.current_user)

    socket |> open_row(nil) |> saved(project)
  end

  def handle_event("remove", %{"row" => "corrections"}, socket) do
    socket |> open_row(nil) |> save(%{"corrections_contact" => ""})
  end

  def handle_event("toggle_group", %{"id" => id}, socket) do
    {:noreply, update(socket, :open_groups, &toggle_in(&1, id))}
  end

  def handle_event("toggle_empty", %{"id" => id}, socket) do
    {:noreply, update(socket, :groups_showing_empty, &toggle_in(&1, id))}
  end

  # Fields aren't form inputs, because the ones that are folded away or don't match
  # the search aren't on the page, and saving the form would untick them
  def handle_event("toggle_field", %{"id" => id}, socket) do
    field = socket.assigns.field_groups |> Enum.flat_map(& &1.fields) |> Enum.find(&(&1.id == id))

    socket
    |> assign(:preview_field, field && field.label)
    |> save_fields(toggle_in(chosen_fields(socket.assigns.settings), id))
  end

  def handle_event("pick_group", %{"id" => id, "pick" => pick}, socket) do
    chosen = chosen_fields(socket.assigns.settings)
    group = Enum.find(socket.assigns.field_groups, &(&1.id == id))

    # Only what's on screen, so that nothing is picked unseen
    shown = group |> shown_fields(socket.assigns) |> Enum.map(& &1.id)
    save_fields(socket, if(pick == "all", do: Enum.uniq(chosen ++ shown), else: chosen -- shown))
  end

  def handle_event("toggle_choice", %{"id" => id}, socket) do
    toggle(socket, :incident_ids, id)
  end

  def handle_event("toggle_personal", %{"id" => id}, socket) do
    toggle(socket, :personal_information_incident_ids, id)
  end

  def handle_event("recheck", _params, socket) do
    {:noreply, assign_check(socket)}
  end

  def handle_event("preview_size", %{"size" => size}, socket) when size in ["phone", "desktop"] do
    {:noreply, assign(socket, :preview_size, size)}
  end

  defp open_row(socket, row),
    do: assign(socket, open: row, field_search: "", choice_search: "")

  defp edits_intro?(%{"_target" => ["settings", "intro_" <> _]}), do: true
  defp edits_intro?(_event), do: false

  defp toggle(socket, field, id) do
    ids = Map.fetch!(socket.assigns.settings, field)
    socket = assign(socket, :preview_show, nil)
    save(socket, %{to_string(field) => toggle_in(ids, id)})
  end

  defp toggle_in(ids, id), do: if(id in ids, do: List.delete(ids, id), else: [id | ids])

  defp chosen_fields(settings),
    do: Enum.map(settings.core_fields, &to_string/1) ++ settings.custom_field_ids

  defp save_fields(socket, ids) do
    core = Enum.map(Settings.core_fields(), &to_string/1)
    socket = assign(socket, :preview_show, socket.assigns.check.first_slug)

    save(socket, %{
      "core_fields" => Enum.filter(ids, &(&1 in core)),
      "custom_field_ids" => Enum.reject(ids, &(&1 in core))
    })
  end

  defp save(socket, params) do
    %{project: project, current_user: user} = socket.assigns

    case Publishing.save_settings(project, params, user) do
      {:ok, project} ->
        saved(socket, project)

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign_changeset(socket, changeset)}
    end
  end

  defp saved(socket, project) do
    Auditor.log(:publishing_settings_changed, %{project_id: project.id}, socket)

    {:noreply,
     socket
     |> assign(:project, project)
     |> update(:preview_version, &(&1 + 1))
     |> assign_changeset(Publishing.change_settings(project))
     |> assign_check()}
  end

  defp upload_error(:too_large), do: "This image is larger than 10 MB."
  defp upload_error(:not_accepted), do: "Use a PNG, JPEG, WebP or GIF image."
  defp upload_error(_), do: "The upload didn't work. Try again."

  defp shown_choices(choices, search) do
    search = search |> String.downcase() |> String.trim()

    choices
    |> Enum.filter(&(String.downcase("#{&1.display_id} #{&1.description}") =~ search))
    |> Enum.take(@choices_shown)
  end

  defp many_fields?(groups),
    do: groups |> Enum.map(&length(&1.fields)) |> Enum.sum() > @many_fields

  defp matches?(field, search),
    do:
      String.contains?(String.downcase(field.label), search |> String.downcase() |> String.trim())

  defp searching?(search), do: String.trim(search) != ""

  # Fields that nobody has filled in add nothing to the site, so they stay out of the
  # way unless they are chosen, searched for or asked for
  defp shown_fields(group, assigns) do
    chosen = chosen_fields(assigns.settings)

    Enum.filter(group.fields, fn field ->
      if searching?(assigns.field_search),
        do: matches?(field, assigns.field_search),
        else:
          field.id in chosen or Map.has_key?(assigns.check.examples, field.id) or
            group.id in assigns.groups_showing_empty
    end)
  end

  defp statuses(), do: Attribute.options(Attribute.get_attribute(:status))

  # The preview shows what is saved, so it can go on while a change has a problem
  defp previewable?(check), do: check.mentions == [] and check.incidents > 0

  defp ready?(settings, check, changeset),
    do: previewable?(check) and changeset.valid? and Settings.complete?(settings)

  # A row with a problem can't be closed by opening another
  defp open?(page, row) do
    page.open == row or
      Enum.any?(page.changeset.errors, fn {field, _} -> field in row_fields(row) end)
  end

  defp row_fields("intro"), do: [:intro_headline, :intro_text]
  defp row_fields("corrections"), do: [:corrections_contact]
  defp row_fields("map"), do: [:map_provider, :map_style_url]
  defp row_fields(_), do: []

  defp example(nil), do: nil

  defp example(%{lat: lat, lon: lon}),
    do: "#{Float.round(lat / 1, 5)}, #{Float.round(lon / 1, 5)}"

  defp example(%Date{} = date), do: Calendar.strftime(date, "%-d %B %Y")
  defp example(%Time{} = time), do: Calendar.strftime(time, "%H:%M")
  defp example(values) when is_list(values), do: Enum.join(values, ", ")
  defp example(value), do: value |> to_string() |> String.slice(0, 200)

  defp count(1, word), do: "1 #{word}"
  defp count(n, word), do: "#{Formatter.format_number(n)} #{word}s"

  defp incidents_summary(%{incident_scope: :all}, _, n),
    do: "#{count(n, "incident")}, finished or not"

  defp incidents_summary(%{incident_scope: :selected}, _, n),
    do: "#{count(n, "incident")} you picked"

  defp incidents_summary(_, false, n), do: count(n, "completed incident")
  defp incidents_summary(%{statuses: []}, true, _), do: "No statuses chosen"

  defp incidents_summary(%{statuses: statuses}, true, n),
    do: "#{count(n, "incident")}: #{statuses |> Enum.reject(&(&1 == "")) |> Enum.join(", ")}"

  # Said whether or not the row is open, so that nobody has to go looking for it
  defp personal_summary(personal, chosen) do
    {added, held} = Enum.split_with(personal, &(&1.id in chosen))

    [
      held != [] && "#{length(held)} held back for showing personal information.",
      added != [] && "#{length(added)} showing personal information will be published."
    ]
    |> Enum.filter(& &1)
    |> Enum.join(" ")
  end

  defp files_count(%{source_media: :files}, check), do: ", #{count(check.files, "file")}"
  defp files_count(_, _), do: nil

  defp blank?(text), do: String.trim(text || "") == ""

  defp map_summary(:openfreemap), do: "OpenFreeMap: streets and places, free"
  defp map_summary(:custom), do: "Your own provider"
  defp map_summary(:outline), do: "Country outlines only"

  attr(:name, :string, required: true)
  attr(:title, :string, required: true)
  attr(:page, :map, required: true)
  attr(:button, :string, default: "Change")
  attr(:removable, :boolean, default: false)
  # Set right there, with nothing to open
  attr(:direct, :boolean, default: false)
  slot(:summary, required: true)
  slot(:inner_block)

  # One thing the owner can decide: what it is set to now and, when open, how to change it
  defp row(assigns) do
    assigns = assign(assigns, :open, open?(assigns.page, assigns.name))

    ~H"""
    <section id={"publish-#{@name}"} class="px-5 py-3.5 scroll-mt-6">
      <div class="flex items-start gap-4">
        <div class="grow min-w-0">
          <h2 class="text-sm font-medium text-gray-900"><%= @title %></h2>
          <div class="mt-0.5 text-sm text-gray-600">
            <%= render_slot(@summary) %>
          </div>
        </div>
        <button
          :if={not @direct}
          type="button"
          phx-click={if(@open, do: "close_row", else: "open_row")}
          phx-value-row={@name}
          phx-target={@page.myself}
          aria-expanded={to_string(@open)}
          aria-label={"#{row_button(@open, @page.changeset.valid?, @button)}: #{@title}"}
          class="text-button flex-none text-sm"
        >
          <%= row_button(@open, @page.changeset.valid?, @button) %>
        </button>
      </div>
      <div :if={@open and not @direct} class="mt-3">
        <%= render_slot(@inner_block) %>
        <button
          :if={@removable}
          type="button"
          phx-click="remove"
          phx-value-row={@name}
          phx-target={@page.myself}
          class="text-button text-sm mt-3"
        >
          Remove
        </button>
      </div>
    </section>
    """
  end

  defp row_button(false, _, label), do: label
  defp row_button(true, true, _), do: "Done"
  defp row_button(true, false, _), do: "Cancel"

  attr(:value, :string, required: true)
  attr(:checked, :boolean, required: true)
  attr(:label, :string, required: true)

  defp media_choice(assigns) do
    ~H"""
    <label class="!flex !mt-0 cursor-pointer !font-normal">
      <input
        type="radio"
        name="settings[source_media]"
        value={@value}
        checked={@checked}
        class="sr-only peer"
      />
      <span class="px-3 py-1.5 rounded-md text-sm text-gray-600 hover:text-gray-900 peer-checked:bg-white peer-checked:text-gray-900 peer-checked:font-medium peer-checked:shadow-sm peer-focus-visible:ring-2 peer-focus-visible:ring-urge-500">
        <%= @label %>
      </span>
    </label>
    """
  end

  attr(:name, :string, required: true)
  attr(:value, :any, required: true)
  attr(:checked, :boolean, required: true)
  attr(:type, :string, default: "radio")
  attr(:label, :string, required: true)
  attr(:hint, :string, default: nil)
  attr(:count, :integer, default: nil)

  defp choice(assigns) do
    ~H"""
    <label class="!flex items-start gap-3 !mt-0 py-1.5 cursor-pointer !font-normal">
      <input
        type={@type}
        name={@name}
        value={@value}
        checked={@checked}
        class={"mt-0.5 h-4 w-4 border-gray-300 text-urge-600 focus:ring-urge-500 " <> if(@type == "checkbox", do: "rounded", else: "rounded-full")}
      />
      <span class="text-sm text-gray-900">
        <%= @label %>
        <span :if={@count} class="text-gray-500 ml-1 tabular-nums">
          <%= Formatter.format_number(@count) %>
        </span>
        <span :if={@hint && @checked} class="block text-gray-500"><%= @hint %></span>
      </span>
    </label>
    """
  end

  attr(:field, :map, required: true)
  attr(:checked, :boolean, required: true)
  attr(:example, :string, default: nil)
  attr(:myself, :any, required: true)

  # Like `incident_choice/1`, it belongs to no form (`form="none"`): it saves itself, and the
  # form around it would save everything a second time.
  #
  # A field readers can see, and what it says in one of the incidents
  defp field_choice(assigns) do
    ~H"""
    <label class="!flex items-start gap-3 !mt-0 px-4 py-2 cursor-pointer hover:bg-gray-50 !font-normal text-sm">
      <input
        type="checkbox"
        checked={@checked}
        form="none"
        phx-click="toggle_field"
        phx-value-id={@field.id}
        phx-target={@myself}
        class="mt-0.5 h-4 w-4 flex-none rounded border-gray-300 text-urge-600 focus:ring-urge-500"
      />
      <span class="grow min-w-0">
        <span class="block text-gray-900 break-words"><%= @field.label %></span>
        <span class="block min-w-0 truncate text-gray-500" title={@example}>
          <%= @example || "Not filled in" %>
        </span>
      </span>
    </label>
    """
  end

  # The project's own attribute group, closed or open. It takes the page's assigns,
  # and has to say which fields are chosen even while they are out of sight.
  attr(:group, :map, required: true)
  attr(:page, :map, required: true)

  defp field_group(assigns) do
    %{group: group, page: page} = assigns
    chosen = chosen_fields(page.settings)
    fields = shown_fields(group, page)
    searching = searching?(page.field_search)

    assigns =
      assign(assigns,
        # The only group needs no heading, and nothing to open it with
        heading: length(page.field_groups) > 1 or many_fields?(page.field_groups),
        open: searching or not many_fields?(page.field_groups) or group.id in page.open_groups,
        fixed: searching or not many_fields?(page.field_groups),
        searching: searching,
        # Short lists are safer to pick from one by one
        pick_all: many_fields?(page.field_groups) and length(fields) > 3,
        chosen: chosen,
        chosen_here: Enum.filter(group.fields, &(&1.id in chosen)),
        fields: fields,
        all_shown_chosen: fields != [] and Enum.all?(fields, &(&1.id in chosen)),
        empty: Enum.reject(group.fields, &(&1.id in chosen or page.check.examples[&1.id]))
      )

    ~H"""
    <div :if={@fields != [] or not @searching} id={"publish-group-#{@group.id}"}>
      <button
        :if={@heading}
        type="button"
        phx-click="toggle_group"
        phx-value-id={@group.id}
        phx-target={@page.myself}
        disabled={@fixed}
        aria-expanded={to_string(@open)}
        class="w-full flex items-center gap-3 px-4 py-3 text-left text-sm enabled:hover:bg-gray-50"
      >
        <Heroicons.chevron_right
          :if={not @fixed}
          mini
          class={"h-5 w-5 flex-none text-gray-400 transition-transform " <> if(@open, do: "rotate-90", else: "")}
        />
        <span class="grow min-w-0">
          <span class="block font-medium text-gray-900"><%= @group.name || "General" %></span>
          <span :if={not @open and @chosen_here != []} class="block truncate text-gray-500">
            <%= Enum.map_join(@chosen_here, ", ", & &1.label) %>
          </span>
        </span>
        <span class="flex-none text-gray-500 tabular-nums">
          <%= length(@chosen_here) %> of <%= length(@group.fields) %>
        </span>
      </button>
      <div :if={@open} class={if(@heading, do: "border-t bg-white", else: "")}>
        <div class="divide-y divide-gray-100 max-h-[28rem] overflow-y-auto">
          <.field_choice
            :for={field <- @fields}
            field={field}
            checked={field.id in @chosen}
            example={example(@page.check.examples[field.id])}
            myself={@page.myself}
          />
        </div>
        <div
          :if={not @searching and (@pick_all or @empty != [])}
          class="flex flex-wrap gap-x-5 gap-y-1 px-4 py-2 border-t border-gray-100 text-sm"
        >
          <button
            :if={@pick_all}
            type="button"
            phx-click="pick_group"
            phx-value-id={@group.id}
            phx-value-pick={if(@all_shown_chosen, do: "none", else: "all")}
            phx-target={@page.myself}
            class="text-button"
          >
            <%= if @all_shown_chosen, do: "Untick all", else: "Tick all" %>
          </button>
          <button
            :if={@empty != []}
            type="button"
            phx-click="toggle_empty"
            phx-value-id={@group.id}
            phx-target={@page.myself}
            class="text-button"
          >
            <%= if @group.id in @page.groups_showing_empty, do: "Hide", else: "Show" %> <%= length(
              @empty
            ) %> not filled in
          </button>
        </div>
      </div>
    </div>
    """
  end

  attr(:form, :any, required: true)
  attr(:field, :atom, required: true)

  # Unlike `error_tag/2`, this doesn't wait until the field has been used: picking
  # your own map provider is a problem until the empty field below it is filled in
  defp problem(assigns) do
    ~H"""
    <p :for={error <- Keyword.get_values(@form.errors, @field)} class="mt-1 text-sm text-critical-700">
      <%= error |> PlatformWeb.ErrorHelpers.translate_error() |> String.capitalize() %>
    </p>
    """
  end

  attr(:incident, :map, required: true)
  attr(:checked, :boolean, required: true)
  attr(:event, :string, required: true)
  attr(:myself, :any, required: true)

  defp incident_choice(assigns) do
    ~H"""
    <label class="!flex items-start gap-3 !mt-0 px-3 py-2 cursor-pointer hover:bg-gray-50 !font-normal">
      <input
        type="checkbox"
        checked={@checked}
        form="none"
        phx-click={@event}
        phx-value-id={@incident.id}
        phx-target={@myself}
        class="mt-0.5 h-4 w-4 rounded border-gray-300 text-urge-600 focus:ring-urge-500"
      />
      <span class="text-sm text-gray-900 min-w-0">
        <span class="font-mono text-gray-500 mr-1"><%= @incident.display_id %></span>
        <%= @incident.description %>
      </span>
    </label>
    """
  end

  def render(assigns) do
    assigns =
      assign(assigns,
        ready: ready?(assigns.settings, assigns.check, assigns.changeset),
        previewable: previewable?(assigns.check),
        chosen:
          assigns.field_groups
          |> Enum.flat_map(& &1.fields)
          |> Enum.filter(&(&1.id in chosen_fields(assigns.settings)))
      )

    ~H"""
    <section class="my-8">
      <div class="mb-5 max-w-prose">
        <p class="sec-head text-xl">Publish</p>
        <p class="sec-subhead">
          A public website of this project, for your own web host. Comments, history and the people who worked on it are never included.
        </p>
      </div>

      <%!-- Clipped rather than hidden, which would stop the preview from staying in view --%>
      <div class="border rounded-lg shadow-sm bg-white overflow-clip">
        <div class="flex flex-wrap items-center gap-x-4 gap-y-3 px-5 py-3 border-b">
          <div class="grow min-w-0 text-sm">
            <p class="font-medium text-gray-900">
              <span id="publish-count"><%= count(@check.incidents, "incident") %></span><%= files_count(
                @settings,
                @check
              ) %>
            </p>
            <p :if={@ready} class="flex items-center gap-1 text-gray-500">
              <Heroicons.check_circle mini class="h-4 w-4 flex-none text-green-600" />
              Ready. No names of people on Atlos were found in the text.
            </p>
          </div>
          <div
            :if={@previewable}
            class="flex rounded-lg bg-gray-100 p-1"
            role="group"
            aria-label="Preview size"
          >
            <button
              :for={{size, label} <- [{"desktop", "Computer"}, {"phone", "Phone"}]}
              type="button"
              phx-click="preview_size"
              phx-value-size={size}
              phx-target={@myself}
              aria-pressed={to_string(@preview_size == size)}
              class={"text-sm px-3 py-1 rounded-md " <> if(@preview_size == size, do: "bg-white shadow-sm text-gray-900 font-medium", else: "text-gray-600 hover:text-gray-900")}
            >
              <%= label %>
            </button>
          </div>
          <div class="flex gap-2">
            <%= if @previewable do %>
              <a
                href={"/projects/#{@project.id}/publish/preview/"}
                target="_blank"
                class="base-button justify-center whitespace-nowrap"
              >
                <Heroicons.arrow_top_right_on_square
                  mini
                  class="-ml-0.5 mr-2 h-5 w-5 text-neutral-400"
                /> Full preview
              </a>
            <% else %>
              <button type="button" disabled class="base-button justify-center opacity-50">
                Full preview
              </button>
            <% end %>
            <%= if @ready do %>
              <.form
                for={%{}}
                action={"/projects/#{@project.id}/publish/download"}
                method="post"
                id="publish-download"
                phx-hook="SiteDownload"
                phx-update="ignore"
              >
                <input type="hidden" name="token" value="" />
                <button type="submit" class="button ~urge @high justify-center disabled:opacity-60">
                  <Heroicons.arrow_down_tray mini class="-ml-0.5 mr-2 h-5 w-5 opacity-75" />
                  <span data-label>Download</span>
                </button>
              </.form>
            <% else %>
              <button type="button" disabled class="button ~neutral @high justify-center opacity-50">
                Download
              </button>
            <% end %>
          </div>
        </div>

        <ul
          :if={not @ready or @check.misleading != [] or @check.left_out != []}
          id="publish-checks"
          class="text-sm flex flex-col gap-3 px-5 py-3 border-b bg-gray-50"
        >
          <li :if={not Settings.complete?(@settings)} class="flex gap-2">
            <Heroicons.exclamation_circle mini class="h-5 w-5 flex-none text-amber-500" />
            <span>
              <a href="#publish-media" class="text-button">Choose whether to show the photos and videos</a>, then you can download. The preview leaves them out until you do.
            </span>
          </li>
          <li :if={not @changeset.valid?} class="flex gap-2">
            <Heroicons.exclamation_circle mini class="h-5 w-5 flex-none text-critical-500" />
            Fix the problem marked in red. Your last change isn't saved yet.
          </li>
          <li :if={@check.incidents == 0} class="flex gap-2">
            <Heroicons.exclamation_circle mini class="h-5 w-5 flex-none text-amber-500" />
            No incidents match your choices yet.
          </li>
          <li :if={@check.mentions != []} class="flex gap-2">
            <Heroicons.exclamation_circle mini class="h-5 w-5 flex-none text-critical-500" />
            <div class="min-w-0">
              <p>Some text names people on Atlos. Take the names out before you publish:</p>
              <ul class="mt-1 text-gray-600 list-disc ml-4 max-h-48 overflow-y-auto">
                <li :for={mention <- @check.mentions} class="break-words">
                  <%= if mention.incident do %>
                    <.link href={"/incidents/#{mention.incident}"} target="_blank" class="text-button">
                        <%= mention.incident %>
                      </.link>,
                  <% end %>
                  <%= mention.field %>: <span class="font-medium"><%= mention.name %></span>
                </li>
              </ul>
              <button type="button" phx-click="recheck" phx-target={@myself} class="text-button mt-1">
                Check again
              </button>
            </div>
          </li>
          <li :if={@check.misleading != []} class="flex gap-2">
            <Heroicons.information_circle mini class="h-5 w-5 flex-none text-amber-500" />
            <div>
              <%= count(length(@check.misleading), "incident") %> marked “Deceptive or Misleading” will be published. The site doesn't show that mark, so make sure the description says it:
              <span class="font-mono text-gray-600">
                <%= @check.misleading |> Enum.map(& &1.display_id) |> Enum.join(", ") %>
              </span>
            </div>
          </li>
          <li :if={@check.left_out != []} class="flex gap-2">
            <Heroicons.information_circle mini class="h-5 w-5 flex-none text-gray-400" />
            <details class="min-w-0">
              <summary class="cursor-pointer">
                <%= count(length(@check.left_out), "file") %> will be left out
              </summary>
              <ul class="mt-1 text-gray-600 list-disc ml-4 max-h-48 overflow-y-auto">
                <li :for={file <- @check.left_out}>
                  <%= file.incident %>: <%= Exporter.reason(file.reason) %>
                </li>
              </ul>
            </details>
          </li>
        </ul>

        <div class="flex flex-col lg:flex-row">
          <.form
            :let={f}
            for={@changeset}
            as={:settings}
            id="publish-form"
            phx-change="save"
            phx-submit="save"
            phx-target={@myself}
            class="phx-form flex-none w-full lg:w-[21rem] xl:w-[24rem]"
          >
            <div class="divide-y">
              <.row name="incidents" title="Incidents" page={assigns}>
                <:summary>
                  <p class="text-gray-900">
                    <%= incidents_summary(@settings, @own_statuses, @check.incidents) %>
                  </p>
                  <p
                    :if={@check.personal_information != [] and not open?(assigns, "incidents")}
                    class="mt-1 text-amber-800"
                  >
                    <%= personal_summary(
                      @check.personal_information,
                      @settings.personal_information_incident_ids
                    ) %>
                  </p>
                </:summary>
                <.choice
                  name="settings[incident_scope]"
                  value="completed"
                  checked={@settings.incident_scope == :by_status and not @own_statuses}
                  label="Completed incidents"
                  count={Map.get(@check.status_counts, "Completed", 0)}
                  hint="The ones your team has finished checking."
                />
                <.choice
                  name="settings[incident_scope]"
                  value="all"
                  checked={@settings.incident_scope == :all}
                  label="Every incident"
                  count={@check.status_counts |> Map.values() |> Enum.sum()}
                  hint="Including unfinished ones. Hidden and deleted incidents still stay out."
                />
                <.choice
                  name="settings[incident_scope]"
                  value="by_status"
                  checked={@settings.incident_scope == :by_status and @own_statuses}
                  label="Incidents with certain statuses"
                />
                <div :if={@settings.incident_scope == :by_status and @own_statuses} class="ml-7 mb-2">
                  <input type="hidden" name="settings[statuses][]" value="" />
                  <.choice
                    :for={status <- statuses()}
                    type="checkbox"
                    name="settings[statuses][]"
                    value={status}
                    checked={status in @settings.statuses}
                    label={status}
                    count={Map.get(@check.status_counts, status, 0)}
                  />
                </div>
                <.choice
                  name="settings[incident_scope]"
                  value="selected"
                  checked={@settings.incident_scope == :selected}
                  label="Let me pick them"
                />
                <div :if={@settings.incident_scope == :selected} class="ml-7 mt-2">
                  <input
                    type="search"
                    name="settings[_choice_search]"
                    value={@choice_search}
                    placeholder="Search incidents"
                    aria-label="Search incidents"
                    phx-debounce="200"
                    class="input-base mb-2"
                  />
                  <div class="border rounded-lg divide-y max-h-72 overflow-y-auto">
                    <.incident_choice
                      :for={incident <- shown_choices(@choices, @choice_search)}
                      incident={incident}
                      checked={incident.id in @settings.incident_ids}
                      event="toggle_choice"
                      myself={@myself}
                    />
                  </div>
                </div>
                <div
                  :if={@check.personal_information != []}
                  id="personal-information"
                  class="mt-4 rounded-lg border border-amber-300 bg-amber-50"
                >
                  <p class="text-sm text-amber-900 px-3 py-2">
                    <%= if length(@check.personal_information) == 1,
                      do: "This one shows personal information, so it's left out unless you tick it.",
                      else:
                        "These show personal information, so they're left out unless you tick them." %>
                  </p>
                  <div class="divide-y bg-white rounded-b-lg max-h-60 overflow-y-auto">
                    <.incident_choice
                      :for={incident <- @check.personal_information}
                      incident={incident}
                      checked={incident.id in @settings.personal_information_incident_ids}
                      event="toggle_personal"
                      myself={@myself}
                    />
                  </div>
                </div>
              </.row>

              <.row name="media" title="Photos and videos" page={assigns} direct>
                <:summary>
                  <div class="inline-flex flex-wrap rounded-lg bg-gray-100 p-1 mt-1">
                    <.media_choice
                      value="files"
                      checked={@settings.source_media == :files}
                      label="Show them"
                    />
                    <.media_choice
                      value="links"
                      checked={@settings.source_media == :links}
                      label="Only link to them"
                    />
                  </div>
                  <span
                    :if={is_nil(@settings.source_media)}
                    class="chip ~yellow inline-block text-xs align-middle ml-1"
                  >
                    Choose one
                  </span>
                  <p :if={@settings.source_media == :files} class="mt-2 text-gray-500">
                    Location and device details are removed first. You're responsible for the right to publish them.
                  </p>
                  <p :if={@settings.source_media == :links} class="mt-2 text-gray-500">
                    A link stops working if the original is taken down.
                  </p>
                </:summary>
              </.row>

              <.row name="details" title="Details" page={assigns}>
                <:summary>
                  <p :if={open?(assigns, "details")} class="text-gray-500">
                    Under each is an example from your incidents. The description, reference and source links are always shown.
                  </p>
                  <p :if={not open?(assigns, "details") and @chosen == []}>
                    Only the description, reference and source links
                  </p>
                  <ul
                    :if={not open?(assigns, "details") and @chosen != []}
                    id="publish-tags"
                    class="flex flex-wrap gap-1.5 mt-1"
                  >
                    <li
                      :for={field <- @chosen}
                      class="inline-flex items-center max-w-full rounded-md bg-gray-100 text-gray-900 pl-2"
                    >
                      <span class="truncate"><%= field.label %></span>
                      <button
                        type="button"
                        phx-click="toggle_field"
                        phx-value-id={field.id}
                        phx-target={@myself}
                        aria-label={"Leave out #{field.label}"}
                        class="p-1 text-gray-400 hover:text-gray-900"
                      >
                        <Heroicons.x_mark mini class="h-4 w-4" />
                      </button>
                    </li>
                  </ul>
                </:summary>
                <input
                  :if={many_fields?(@field_groups)}
                  type="search"
                  name="settings[_field_search]"
                  value={@field_search}
                  placeholder="Search attributes"
                  aria-label="Search attributes"
                  phx-debounce="200"
                  class="input-base mb-3"
                />
                <div class="border rounded-lg divide-y overflow-hidden">
                  <.field_group :for={group <- @field_groups} group={group} page={assigns} />
                  <p
                    :if={
                      searching?(@field_search) and
                        Enum.all?(@field_groups, &(shown_fields(&1, assigns) == []))
                    }
                    class="px-4 py-3 text-sm text-gray-500"
                  >
                    No attributes match your search.
                  </p>
                </div>
              </.row>

              <.row
                name="header"
                title="Logo or header image"
                page={assigns}
                button={if @settings.header_image, do: "Change", else: "Add"}
                removable={not is_nil(@settings.header_image)}
              >
                <:summary>
                  <%= if @settings.header_image do %>
                    <%= if @settings.header_style == :banner,
                      do: "An image across the top",
                      else: "A logo beside the name" %>
                    <img
                      src={"/projects/#{@project.id}/publish/preview/#{Publishing.header_path(@settings)}"}
                      alt="Your image"
                      class="mt-2 max-h-12 max-w-full rounded border bg-white object-contain"
                    />
                  <% else %>
                    None. The site shows the project's name.
                  <% end %>
                </:summary>
                <div :if={@settings.header_image} class="mb-3">
                  <.choice
                    name="settings[header_style]"
                    value="logo"
                    checked={@settings.header_style == :logo}
                    label="Logo"
                    hint="In the top bar, beside the project's name."
                  />
                  <.choice
                    name="settings[header_style]"
                    value="banner"
                    checked={@settings.header_style == :banner}
                    label="Header"
                    hint="Across the whole page, above the top bar. Wide images fit best, such as 2400 by 300. Tall ones are cropped."
                  />
                </div>
                <label
                  phx-drop-target={@uploads.header.ref}
                  class="!flex !mt-0 flex-col items-center gap-1 px-4 py-5 border border-dashed border-gray-300 rounded-lg cursor-pointer text-center text-sm !font-normal hover:border-gray-400 focus-within:ring-2 focus-within:ring-urge-500"
                >
                  <span class="text-button">
                    <%= cond do %>
                      <% Enum.any?(@uploads.header.entries, & &1.valid?) -> %>
                        Uploading…
                      <% @settings.header_image -> %>
                        Replace the image
                      <% true -> %>
                        Choose an image
                    <% end %>
                  </span>
                  <span class="text-gray-500">
                    or drop it here. PNG, JPEG, WebP or GIF, up to 10 MB.
                  </span>
                  <.live_file_input upload={@uploads.header} class="sr-only" />
                </label>
                <p
                  :for={
                    message <-
                      Enum.uniq(
                        Enum.map(
                          upload_errors(@uploads.header) ++
                            Enum.flat_map(
                              @uploads.header.entries,
                              &upload_errors(@uploads.header, &1)
                            ),
                          &upload_error/1
                        ) ++ List.wrap(@header_error)
                      )
                  }
                  class="mt-2 text-sm text-red-700"
                  role="alert"
                >
                  <%= message %>
                </p>
              </.row>

              <.row
                name="intro"
                title="Introduction"
                page={assigns}
                button={if(@settings.intro_enabled, do: "Change", else: "Add")}
                removable
              >
                <:summary>
                  <p :if={@settings.intro_enabled} class="text-gray-900 truncate">
                    <%= if blank?(@settings.intro_headline),
                      do: @project.name,
                      else: @settings.intro_headline %>
                  </p>
                  <p :if={not @settings.intro_enabled}>None. The site opens on the map.</p>
                </:summary>
                <div class="flex flex-col gap-4">
                  <div>
                    <%= label(f, :intro_headline, "Headline") %>
                    <%= text_input(f, :intro_headline,
                      placeholder: @project.name,
                      phx_debounce: "600",
                      class: "mt-1"
                    ) %>
                    <.problem form={f} field={:intro_headline} />
                  </div>
                  <div>
                    <%= label(f, :intro_text, "Text") %>
                    <%= textarea(f, :intro_text,
                      placeholder: @project.description,
                      rows: 4,
                      phx_debounce: "600",
                      class: "mt-1"
                    ) %>
                    <.problem form={f} field={:intro_text} />
                  </div>
                </div>
              </.row>

              <.row
                name="corrections"
                title="Corrections"
                page={assigns}
                button={if(blank?(@settings.corrections_contact), do: "Add", else: "Change")}
                removable={not blank?(@settings.corrections_contact)}
              >
                <:summary>
                  <p :if={not blank?(@settings.corrections_contact)} class="text-gray-900 truncate">
                    <%= @settings.corrections_contact %>
                  </p>
                  <p :if={blank?(@settings.corrections_contact)}>
                    <%= if open?(assigns, "corrections"),
                      do: "Where readers can write if something is wrong.",
                      else: "No link for readers to report a mistake" %>
                  </p>
                </:summary>
                <%= text_input(f, :corrections_contact,
                  placeholder: "corrections@example.org or https://…",
                  "aria-label": "Where to report corrections",
                  phx_debounce: "blur"
                ) %>
                <.problem form={f} field={:corrections_contact} />
              </.row>

              <.row name="map" title="Background map" page={assigns}>
                <:summary>
                  <p class="text-gray-900"><%= map_summary(@settings.map_provider) %></p>
                </:summary>
                <p class="text-sm text-gray-500 mb-1">
                  Each reader's browser loads the map from the provider, not from Atlos.
                </p>
                <.choice
                  name="settings[map_provider]"
                  value="openfreemap"
                  checked={@settings.map_provider == :openfreemap}
                  label="OpenFreeMap"
                  hint="Streets and places. Free, with no account, but run by volunteers without guarantees."
                />
                <.choice
                  name="settings[map_provider]"
                  value="custom"
                  checked={@settings.map_provider == :custom}
                  label="My own provider"
                  hint="For example MapTiler or Stadia Maps, with your own account."
                />
                <div :if={@settings.map_provider == :custom} class="ml-7 my-2">
                  <%= text_input(f, :map_style_url,
                    placeholder: "https://…/style.json",
                    "aria-label": "Address of your map style",
                    phx_debounce: "blur"
                  ) %>
                  <.problem form={f} field={:map_style_url} />
                  <p class="text-sm text-gray-500 mt-1">
                    Any key in this address will be public. Limit it to your site in your provider's settings.
                  </p>
                </div>
                <.choice
                  name="settings[map_provider]"
                  value="outline"
                  checked={@settings.map_provider == :outline}
                  label="Country outlines only"
                  hint="Nothing is loaded from anyone else. Best for projects that cover whole countries."
                />
              </.row>
            </div>
          </.form>

          <%!-- `data-sticky` lets this stay in view; see the app's layout --%>
          <div
            data-sticky
            class="order-first lg:order-none grow min-w-0 bg-gray-100 border-b lg:border-b-0 lg:border-l"
          >
            <div
              :if={@previewable}
              id="publish-live"
              phx-hook="SitePreview"
              data-src={"/projects/#{@project.id}/publish/preview/"}
              data-size={@preview_size}
              data-version={@preview_version}
              data-show={@preview_show}
              data-field={@preview_field}
              class={"relative lg:sticky lg:top-0 max-h-screen " <> if(@preview_size == "phone", do: "h-[40rem]", else: "aspect-[4/3]")}
            >
              <p class="absolute inset-0 flex items-center justify-center text-sm text-gray-500">
                Loading your site…
              </p>
              <div
                id="publish-live-frame"
                data-frame
                phx-update="ignore"
                class="absolute inset-0 overflow-hidden"
              >
              </div>
            </div>
            <p
              :if={not @previewable}
              class="h-48 lg:h-full px-8 flex items-center justify-center text-center text-sm text-gray-500"
            >
              Your site shows up here once the points above are sorted out.
            </p>
          </div>
        </div>

        <div class="px-5 py-3 border-t text-sm text-gray-500">
          <p>
            Only project owners can see the preview. Nothing is public until you put the download online yourself.
          </p>
          <details id="publish-online" class="mt-1">
            <summary class="text-button cursor-pointer">How to put it online</summary>
            <p
              id="publish-download-status"
              phx-update="ignore"
              role="status"
              class="mt-2 font-medium text-gray-900 empty:hidden"
            >
            </p>
            <ol class="list-decimal ml-5 mt-2 flex flex-col gap-1 text-gray-600">
              <li>Unzip the download.</li>
              <li>
                Upload everything in its “site” folder to a web host, such as Netlify, Cloudflare Pages, GitHub Pages or your own server.
              </li>
              <li>To update the site later, download it again and replace the old files.</li>
            </ol>
          </details>
        </div>
      </div>
    </section>
    """
  end
end
