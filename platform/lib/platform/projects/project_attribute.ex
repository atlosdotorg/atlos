defmodule Platform.Projects.ProjectAttribute do
  use Ecto.Schema
  import Ecto.Changeset

  alias Platform.Material.Attribute

  # One ceiling for every option list, hand-written or grown by use. `attributes`
  # is an embedded JSON column on `projects`, read on nearly every request and
  # rewritten whenever a value is added, and every option is rendered into the
  # page wherever the attribute can be edited or filtered. There's some headroom
  # (pages get noticeably slow at around 5,000 options), but going beyond that needs
  # the options to live in their own table, and the inputs to search them on the server.
  @max_options 512
  @max_option_length 50

  def max_options, do: @max_options
  def max_option_length, do: @max_option_length

  @derive {Jason.Encoder,
           only: [:name, :description, :type, :options, :allow_user_defined_options]}
  @primary_key {:id, :binary_id, autogenerate: true}
  embedded_schema do
    field(:name, :string)
    field(:description, :string, default: "")
    field(:type, Ecto.Enum, values: [:select, :text, :date, :multi_select])
    field(:options, {:array, :string}, default: [])

    # When true, a `:multi_select` attribute behaves like the built-in Tags
    # attribute: any value may be entered, not just those in `options`. New values
    # are added to `options` when they're used. Useful for open-ended entities
    # (license plates, officer IDs, callsigns).
    field(:allow_user_defined_options, :boolean, default: false)
    # empty string if not a decorator
    field(:decorator_for, :string, default: "")
    field(:enabled, :boolean, default: true)
    field(:ordering, :integer, default: 0)

    # JSON array of options
    field(:options_json, :string, virtual: true)
  end

  def compatible_types(current_type) do
    case current_type do
      :select -> [:select, :multi_select]
      :multi_select -> [:multi_select]
      :text -> [:text]
      :date -> [:date]
      nil -> [:select, :multi_select, :text, :date]
      other -> [other]
    end
  end

  @doc """
  Changeset for project attributes. Note that to change options, you must pass
  in a JSON array of options (in the `options_json` field), rather than the
  options themselves.
  """
  def changeset(%__MODULE__{} = attribute, attrs \\ %{}) do
    json_options =
      Map.get(attrs, "options_json", Jason.encode!(attribute.options))
      |> then(&if &1 == "", do: Jason.encode!(attribute.options), else: &1)

    attribute
    |> cast(attrs, [
      :name,
      :ordering,
      :type,
      :options_json,
      :id,
      :description,
      :decorator_for,
      :enabled,
      :allow_user_defined_options
    ])
    |> cast(%{options_json: json_options}, [:options_json])
    |> cast(
      %{options: Jason.decode!(json_options)},
      [:options]
    )
    |> validate_required([:type])
    |> then(fn changeset ->
      if get_field(changeset, :enabled) == true do
        validate_required(changeset, [:name], description: "Please provide a value.")
      else
        changeset
      end
    end)
    |> validate_length(:name, min: 1, max: 240)
    # Strip whitespace from the attribute name
    |> then(fn changeset ->
      case get_field(changeset, :name) do
        nil -> changeset
        name -> put_change(changeset, :name, String.trim(name))
      end
    end)
    |> validate_length(:description, min: 0, max: 240)
    |> validate_inclusion(:type, [:select, :text, :date, :multi_select])
    |> validate_change(:type, fn :type, type ->
      if type != attribute.type and not Enum.member?(compatible_types(attribute.type), type) do
        [type: "This is an invalid type for this attribute."]
      else
        []
      end
    end)
    # Only `:multi_select` supports user-defined options (this mirrors the core
    # `Attribute` validation, which only honors the flag for multi-selects).
    |> then(fn changeset ->
      if get_field(changeset, :type) != :multi_select do
        put_change(changeset, :allow_user_defined_options, false)
      else
        changeset
      end
    end)
    |> then(fn changeset ->
      if Enum.member?([:select, :multi_select], get_field(changeset, :type)) do
        # When new values are allowed, a predefined option list is optional --
        # an attribute like "License Plates" starts out empty and grows itself.
        {min_options, message} =
          if get_field(changeset, :allow_user_defined_options) do
            {0, "You may provide at most #{@max_options} options."}
          else
            {1, "You must provide between 1 and #{@max_options} options."}
          end

        changeset
        |> validate_required([:options])
        |> validate_length(:options, min: min_options, max: @max_options, message: message)
        |> validate_change(:options, fn :options, options ->
          if Enum.any?(options, fn option -> String.length(option) > @max_option_length end) do
            [options: "An option cannot be longer than #{@max_option_length} characters"]
          else
            []
          end
        end)
        |> validate_change(:options, fn :options, options ->
          if Enum.count(options) != Enum.count(Enum.uniq(options)) do
            [options: "You may not have duplicate options."]
          else
            []
          end
        end)
      else
        changeset
      end
    end)
  end

  @doc """
  Convert the given ProjectAttribute into an attribute.
  """
  def to_attribute(%__MODULE__{} = attribute) do
    %Attribute{
      schema_field: :project_attributes,
      name: attribute.id,
      label: attribute.name || "Untitled",
      type: attribute.type,
      options: attribute.options,
      allow_user_defined_options: attribute.allow_user_defined_options,
      description: attribute.description,
      pane: if(attribute.decorator_for != "", do: :not_shown, else: :attributes),
      required: false,
      is_decorator: attribute.decorator_for != "",
      parent: if(attribute.decorator_for != "", do: attribute.decorator_for, else: nil)
    }
  end

  def default_attributes() do
    [
      %__MODULE__{
        name: "Incident Type",
        type: :multi_select,
        description: "What kind of incident is this?",
        options:
          Platform.Material.Attribute.options(Platform.Material.Attribute.get_attribute(:type))
      },
      %__MODULE__{
        name: "Reported Near",
        type: :text,
        description: "Where was the incident reported to be near?"
      },
      %__MODULE__{
        name: "Impact",
        type: :multi_select,
        description: "What is damaged, harmed, or lost in this incident?",
        options:
          Platform.Material.Attribute.options(Platform.Material.Attribute.get_attribute(:impact))
      },
      %__MODULE__{
        name: "Equipment Used",
        type: :multi_select,
        description:
          "What equipment — weapon, military infrastructure, etc. — is used in the incident?",
        options:
          Platform.Material.Attribute.options(
            Platform.Material.Attribute.get_attribute(:equipment)
          )
      }
    ]
  end

  def does_project_have_default_attributes?(%Platform.Projects.Project{} = project) do
    project.attributes
    |> Enum.all?(fn attribute ->
      with default <- Enum.find(default_attributes(), &(&1.name == attribute.name)),
           true <- default != nil,
           true <- default.type == attribute.type,
           true <- default.options == attribute.options,
           true <- default.description == attribute.description do
        true
      else
        _ -> false
      end
    end)
  end
end
