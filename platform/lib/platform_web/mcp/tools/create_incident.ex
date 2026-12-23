defmodule PlatformWeb.MCP.Tools.CreateIncident do
  @behaviour PlatformWeb.MCP.Tool

  alias Platform.Material
  alias Platform.Material.Attribute
  alias PlatformWeb.APISerialization
  alias PlatformWeb.MCP.Tools.Helpers

  @impl true
  def name, do: "create_incident"

  @impl true
  def title, do: "Create incident"

  @impl true
  def description do
    "Create a new incident in a project. `description` and `sensitive` are required " <>
      "core attributes. Additional attributes — core or project-defined — can be set via " <>
      "the `attributes` map, keyed by the attribute ids returned by `get_project`. URLs " <>
      "passed in `urls` are attached as source material and archived (and submitted to the " <>
      "Internet Archive, if the project syncs with it). Returns the created incident, " <>
      "including its slug."
  end

  @impl true
  def input_schema do
    %{
      "type" => "object",
      "properties" => %{
        "project" => Helpers.project_argument_schema("The project to create the incident in."),
        "description" => %{
          "type" => "string",
          "description" => "A one-sentence description of the incident (8-240 characters)."
        },
        "sensitive" => %{
          "type" => "array",
          "items" => %{"type" => "string"},
          "description" =>
            "Sensitivity flags, e.g. [\"Not Sensitive\"] or values like \"Graphic Violence\" or \"Personal Information Visible\". Call get_project for the valid options."
        },
        "attributes" => %{
          "type" => "object",
          "description" =>
            "Additional attribute values, keyed by attribute id from get_project (core name or project-defined UUID)."
        },
        "urls" => %{
          "type" => "array",
          "items" => %{"type" => "string"},
          "description" =>
            "URLs to attach as source material and archive. Must begin with http:// or https://."
        },
        "geolocation" => %{
          "type" => "string",
          "description" => "The incident's location, as \"latitude,longitude\"."
        }
      },
      "required" => ["description", "sensitive"],
      "additionalProperties" => false
    }
  end

  @impl true
  def required_permission, do: :edit

  @impl true
  def read_only?, do: false

  @impl true
  def hints, do: %{openWorldHint: true}

  @impl true
  def call(context, args) do
    with {:ok, project} <- Helpers.resolve_project(context, args),
         :ok <- authorize(context, project),
         {:ok, values} <- attribute_values(args),
         {:ok, attributes} <- resolve_attributes(project, values),
         :ok <- check_settable(context, project, attributes),
         {:ok, urls} <- urls(args) do
      attributes
      |> Enum.reduce(%{}, fn {_id, attribute, value}, params ->
        Material.generate_attribute_change_params(attribute, value, project, params)
      end)
      |> Map.merge(%{"project_id" => project.id, "urls" => Jason.encode!(urls)})
      |> put_location(args["geolocation"])
      |> then(&create(context, &1, for({_id, attribute, _value} <- attributes, do: attribute)))
    end
  end

  defp authorize(context, project) do
    if Helpers.can_create_media?(context, project),
      do: :ok,
      else: {:error, "not authorized to create incidents in this project"}
  end

  # The description and sensitivity are arguments of their own, but are
  # otherwise attributes like any other.
  defp attribute_values(args) do
    case args["attributes"] || %{} do
      attributes when is_map(attributes) ->
        core = args |> Map.take(["description", "sensitive"]) |> Map.reject(&is_nil(elem(&1, 1)))
        {:ok, Map.merge(attributes, core)}

      _ ->
        {:error, "attributes must be a map of attribute id to value"}
    end
  end

  defp resolve_attributes(project, values) do
    attributes =
      Enum.map(values, fn {id, value} ->
        {id, Attribute.get_attribute(id, project: project), value}
      end)

    unknown =
      for {id, attribute, _value} <- attributes,
          is_nil(attribute) or attribute.deprecated == true,
          do: id

    case unknown do
      [] ->
        {:ok, attributes}

      unknown ->
        {:error,
         "unknown attributes: #{inspect(unknown)}; call get_project to list this project's attribute ids"}
    end
  end

  defp check_settable(context, project, attributes) do
    forbidden =
      for {id, %Attribute{is_restricted: true} = attribute, _value} <- attributes,
          not Helpers.can_set_restricted_attribute?(context, project, attribute),
          do: id

    cond do
      Enum.any?(attributes, &match?({_, %Attribute{type: :multi_users}, _}, &1)) ->
        {:error,
         "assignees can't be set when creating an incident; create it, then set them with update_incident_attribute"}

      forbidden != [] ->
        {:error,
         "only project owners and managers can set restricted attributes: #{inspect(forbidden)}"}

      true ->
        :ok
    end
  end

  defp urls(args) do
    case args["urls"] || [] do
      urls when is_list(urls) ->
        with :ok <- Helpers.validate_urls(urls), do: {:ok, urls}

      _ ->
        {:error, "urls must be an array of URLs"}
    end
  end

  defp put_location(params, nil), do: params
  defp put_location(params, location), do: Map.put(params, "location", location)

  defp create(context, params, attributes) do
    case Material.create_media_audited(context.actor, params, attributes: attributes) do
      {:ok, media} ->
        media = Platform.Repo.preload(media, [:project, :versions])

        Helpers.audit(context, :media_created, %{media_slug: media.slug})

        {:ok, %{incident: APISerialization.incident_summary(media)}}

      {:error, changeset} ->
        {:error, Helpers.changeset_errors(changeset)}
    end
  end
end
