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

  # Enough to see what there is; the search finds the rest
  @choices_shown 50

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
     |> assign_new(:open_extras, fn -> [] end)
     |> assign_changeset(Publishing.change_settings(assigns.project))
     |> assign_check()}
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
  def handle_event("save", %{"settings" => params}, socket) do
    params = Map.drop(params, ["_choice_search"])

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

  def handle_event("open_extra", %{"extra" => extra}, socket) do
    socket = update(socket, :open_extras, &Enum.uniq([extra | &1]))
    if extra == "intro", do: save(socket, %{"intro_enabled" => true}), else: {:noreply, socket}
  end

  def handle_event("close_extra", %{"extra" => extra}, socket) do
    socket = update(socket, :open_extras, &List.delete(&1, extra))

    case extra do
      # What was written stays, in case it's added again
      "intro" -> save(socket, %{"intro_enabled" => false})
      "corrections" -> save(socket, %{"corrections_contact" => ""})
      "map" -> {:noreply, socket}
    end
  end

  def handle_event("search_choices", %{"value" => search}, socket) do
    {:noreply, assign(socket, :choice_search, search)}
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

  defp toggle(socket, field, id) do
    ids = Map.fetch!(socket.assigns.settings, field)
    save(socket, %{to_string(field) => if(id in ids, do: List.delete(ids, id), else: [id | ids])})
  end

  defp save(socket, params) do
    %{project: project, current_user: user} = socket.assigns

    case Publishing.save_settings(project, params, user) do
      {:ok, project} ->
        Auditor.log(:publishing_settings_changed, %{project_id: project.id}, socket)

        {:noreply,
         socket
         |> assign(:project, project)
         |> assign_changeset(Publishing.change_settings(project))
         |> assign_check()}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign_changeset(socket, changeset)}
    end
  end

  defp shown_choices(choices, search) do
    search = search |> String.downcase() |> String.trim()

    choices
    |> Enum.filter(&(String.downcase("#{&1.display_id} #{&1.description}") =~ search))
    |> Enum.take(@choices_shown)
  end

  defp core_fields(project) do
    Attribute.attributes(project: project)
    |> Enum.filter(&(&1.name in Settings.core_fields()))
    |> Enum.map(&{&1.label, &1.name})
  end

  defp custom_fields(project) do
    Attribute.attributes(project: project)
    |> Enum.filter(&(&1.schema_field == :project_attributes))
    |> Enum.map(&{&1.label, &1.name})
  end

  defp statuses(), do: Attribute.options(Attribute.get_attribute(:status))

  defp ready?(settings, check, changeset) do
    changeset.valid? and Settings.complete?(settings) and check.mentions == [] and
      check.incidents > 0
  end

  defp count(1, word), do: "1 #{word}"
  defp count(n, word), do: "#{Formatter.format_number(n)} #{word}s"

  defp map_summary(:openfreemap), do: "OpenFreeMap: streets and places, free"
  defp map_summary(:custom), do: "Your own provider"
  defp map_summary(:outline), do: "Country outlines only"

  attr(:id, :string, required: true)
  attr(:number, :integer, required: true)
  attr(:title, :string, required: true)
  attr(:subtitle, :string, default: nil)
  slot(:inner_block, required: true)

  defp step(assigns) do
    ~H"""
    <section id={@id} class="p-6 flex gap-4 scroll-mt-6">
      <span
        class="flex-none h-7 w-7 rounded-full bg-urge-50 text-urge-700 text-sm font-medium flex items-center justify-center"
        aria-hidden="true"
      >
        <%= @number %>
      </span>
      <div class="grow min-w-0">
        <h2 class="text-lg font-medium text-gray-900"><%= @title %></h2>
        <p :if={@subtitle} class="text-sm text-gray-500"><%= @subtitle %></p>
        <div class="mt-3"><%= render_slot(@inner_block) %></div>
      </div>
    </section>
    """
  end

  attr(:name, :string, required: true)
  attr(:title, :string, required: true)
  attr(:summary, :string, required: true)
  attr(:open, :boolean, required: true)
  attr(:open_label, :string, default: "Add")
  attr(:close_label, :string, default: "Remove")
  attr(:myself, :any, required: true)
  slot(:inner_block, required: true)

  defp extra(assigns) do
    ~H"""
    <div id={"publish-extra-#{@name}"} class="py-4 first:pt-0 last:pb-0">
      <div class="flex items-center justify-between gap-4">
        <div class="min-w-0">
          <p class="text-sm font-medium text-gray-900"><%= @title %></p>
          <p class="text-sm text-gray-500"><%= @summary %></p>
        </div>
        <button
          type="button"
          phx-click={if(@open, do: "close_extra", else: "open_extra")}
          phx-value-extra={@name}
          phx-target={@myself}
          aria-expanded={to_string(@open)}
          aria-label={"#{if(@open, do: @close_label, else: @open_label)}: #{@title}"}
          class="base-button flex-none"
        >
          <%= if @open, do: @close_label, else: @open_label %>
        </button>
      </div>
      <div :if={@open} class="mt-3"><%= render_slot(@inner_block) %></div>
    </div>
    """
  end

  attr(:name, :string, required: true)
  attr(:value, :any, required: true)
  attr(:checked, :boolean, required: true)
  attr(:type, :string, default: "radio")
  attr(:label, :string, required: true)
  attr(:hint, :string, default: nil)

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
        <span :if={@hint} class="block text-gray-500"><%= @hint %></span>
      </span>
    </label>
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
    assigns = assign(assigns, :ready, ready?(assigns.settings, assigns.check, assigns.changeset))

    ~H"""
    <section class="flex flex-col lg:flex-row gap-8 my-8 items-start">
      <div class="grow min-w-0 w-full">
        <div class="mb-6 max-w-prose">
          <p class="sec-head text-xl">Publish</p>
          <p class="sec-subhead">
            Make a public website from this project, to put on your own web host. Comments, history and the people who worked on it are never included.
          </p>
        </div>
        <.form
          :let={f}
          for={@changeset}
          as={:settings}
          id="publish-form"
          phx-change="save"
          phx-submit="save"
          phx-target={@myself}
          class="phx-form"
        >
          <.card no_pad={true} class="border">
            <div class="divide-y">
              <.step id="publish-incidents" number={1} title="Which incidents do you want to publish?">
                <.choice
                  name="settings[incident_scope]"
                  value="completed"
                  checked={@settings.incident_scope == :by_status and not @own_statuses}
                  label="Completed incidents"
                  hint="The ones your team has finished checking."
                />
                <.choice
                  name="settings[incident_scope]"
                  value="by_status"
                  checked={@settings.incident_scope == :by_status and @own_statuses}
                  label="Incidents with certain statuses"
                />
                <div
                  :if={@settings.incident_scope == :by_status and @own_statuses}
                  class="ml-7 mb-2 grid sm:grid-cols-2 gap-x-6"
                >
                  <input type="hidden" name="settings[statuses][]" value="" />
                  <.choice
                    :for={status <- statuses()}
                    type="checkbox"
                    name="settings[statuses][]"
                    value={status}
                    checked={status in @settings.statuses}
                    label={status}
                  />
                </div>
                <.choice
                  name="settings[incident_scope]"
                  value="all"
                  checked={@settings.incident_scope == :all}
                  label="Every incident"
                  hint="Including unfinished ones. Hidden and deleted incidents still stay out."
                />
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
                    phx-keyup="search_choices"
                    phx-target={@myself}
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
                    Left out because they show personal information. Tick one to publish it anyway.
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
              </.step>

              <.step id="publish-media" number={2} title="Do you want to show the photos and videos?">
                <.choice
                  name="settings[source_media]"
                  value="files"
                  checked={@settings.source_media == :files}
                  label="Yes, put them on the site"
                  hint="Location and device details are removed first. You're responsible for the right to publish them."
                />
                <.choice
                  name="settings[source_media]"
                  value="links"
                  checked={@settings.source_media == :links}
                  label="No, only link to where they came from"
                  hint="A link stops working if the original is taken down."
                />
              </.step>

              <.step
                id="publish-details"
                number={3}
                title="What should readers see about each incident?"
                subtitle="The description, reference and source links are always shown."
              >
                <input type="hidden" name="settings[core_fields][]" value="" />
                <input type="hidden" name="settings[custom_field_ids][]" value="" />
                <div class="grid sm:grid-cols-2 gap-x-6">
                  <.choice
                    :for={{label, name} <- core_fields(@project)}
                    type="checkbox"
                    name="settings[core_fields][]"
                    value={name}
                    checked={name in @settings.core_fields}
                    label={label}
                  />
                  <.choice
                    :for={{label, id} <- custom_fields(@project)}
                    type="checkbox"
                    name="settings[custom_field_ids][]"
                    value={id}
                    checked={id in @settings.custom_field_ids}
                    label={label}
                  />
                </div>
              </.step>

              <section id="publish-extras" class="p-6 pl-[4.25rem]">
                <h2 class="text-lg font-medium text-gray-900 mb-4">Optional extras</h2>
                <div class="divide-y">
                  <.extra
                    name="intro"
                    title="Introduction"
                    summary="A headline and a few words that readers see first."
                    open={@settings.intro_enabled}
                    myself={@myself}
                  >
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
                  </.extra>

                  <.extra
                    name="corrections"
                    title="“Report a correction” link"
                    summary="Tells readers where to write if something is wrong."
                    open={
                      "corrections" in @open_extras or @settings.corrections_contact not in [nil, ""]
                    }
                    myself={@myself}
                  >
                    <%= text_input(f, :corrections_contact,
                      placeholder: "corrections@example.org or https://…",
                      "aria-label": "Where to report corrections",
                      phx_debounce: "blur"
                    ) %>
                    <.problem form={f} field={:corrections_contact} />
                  </.extra>

                  <.extra
                    name="map"
                    title="Background map"
                    summary={map_summary(@settings.map_provider)}
                    open={"map" in @open_extras}
                    open_label="Change"
                    close_label="Done"
                    myself={@myself}
                  >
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
                  </.extra>
                </div>
              </section>
            </div>
          </.card>
        </.form>
      </div>

      <%!-- `data-sticky` lets this stay in view; see the app's layout --%>
      <aside data-sticky class="w-full lg:w-80 flex-none lg:sticky lg:top-6">
        <.card class="border">
          <p class="sec-head">Your site</p>
          <p class="text-3xl font-medium mt-2" id="publish-count">
            <%= count(@check.incidents, "incident") %>
          </p>
          <p :if={@settings.source_media == :files} class="text-sm text-gray-500">
            <%= count(@check.files, "file") %>
          </p>

          <ul class="mt-4 text-sm flex flex-col gap-3" id="publish-checks">
            <li :if={not Settings.complete?(@settings)} class="flex gap-2">
              <Heroicons.exclamation_circle mini class="h-5 w-5 flex-none text-amber-500" />
              <span>
                First, <a href="#publish-media" class="text-button">choose whether to show the photos and videos</a>.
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
                      <.link
                        href={"/incidents/#{mention.incident}"}
                        target="_blank"
                        class="text-button"
                      >
                        <%= mention.incident %>
                      </.link>,
                    <% end %>
                    <%= mention.field %>: <span class="font-medium"><%= mention.name %></span>
                  </li>
                </ul>
                <button
                  type="button"
                  phx-click="recheck"
                  phx-target={@myself}
                  class="text-button mt-1"
                >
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
            <li :if={@ready} class="flex gap-2">
              <Heroicons.check_circle mini class="h-5 w-5 flex-none text-green-600" />
              Ready. No names of people on Atlos were found in the text.
            </li>
          </ul>

          <div class="mt-6 flex flex-col">
            <%= if @ready do %>
              <a
                href={"/projects/#{@project.id}/publish/preview/"}
                target="_blank"
                class="base-button justify-center"
              >
                <Heroicons.eye mini class="-ml-0.5 mr-2 h-5 w-5 text-neutral-400" /> Preview the site
              </a>
            <% else %>
              <button type="button" disabled class="base-button justify-center opacity-50">
                Preview the site
              </button>
            <% end %>
            <p class="text-sm text-gray-500 mt-2">
              Opens the site in a new tab, so you can click around as a reader would. Only project owners can open it.
            </p>

            <%= if @ready do %>
              <%= button(
                to: "/projects/#{@project.id}/publish/download",
                method: :post,
                class: "button ~urge @high justify-center w-full mt-5"
              ) do %>
                <Heroicons.arrow_down_tray mini class="-ml-0.5 mr-2 h-5 w-5 opacity-75" />
                Download the site
              <% end %>
            <% else %>
              <button
                type="button"
                disabled
                class="button ~neutral @high justify-center opacity-50 mt-5"
              >
                Download the site
              </button>
            <% end %>
            <p class="text-sm text-gray-500 mt-2">
              You get a ZIP. Put its “site” folder on any web host. Nothing is public until you do. To update it later, download it again.
            </p>
          </div>
        </.card>
      </aside>
    </section>
    """
  end
end
