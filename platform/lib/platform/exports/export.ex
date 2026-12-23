defmodule Platform.Exports.Export do
  @moduledoc """
  A file that a user asked us to prepare, containing incidents.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :binary_id, autogenerate: true}
  @timestamps_opts [type: :utc_datetime]
  schema "exports" do
    # A spreadsheet of incidents, or a ZIP file of everything in a project
    field :type, Ecto.Enum, values: [:csv, :full]
    field :status, Ecto.Enum, values: [:queued, :running, :complete, :failed, :expired]

    # The search whose results we export, as in the URL of the incidents page
    field :params, :map, default: %{}

    # The projects whose data is in the export, and the roles that the user had in them
    field :project_roles, :map, default: %{}

    field :incidents_done, :integer, default: 0
    field :incidents_total, :integer

    # How often we started preparing it
    field :attempts, :integer, default: 0

    field :file_key, :string
    # While the file is being uploaded
    field :upload_id, :string
    field :file_size, :integer
    # Files that we couldn't retrieve, and that the export therefore doesn't contain
    field :missing_files, :integer, default: 0
    field :completed_at, :utc_datetime
    field :expires_at, :utc_datetime

    belongs_to :user, Platform.Accounts.User, type: :binary_id
    belongs_to :project, Platform.Projects.Project, type: :binary_id

    timestamps()
  end

  @doc false
  def changeset(export, attrs) do
    export
    |> cast(attrs, __schema__(:fields) -- [:id, :inserted_at, :updated_at])
    |> validate_required([:type, :status, :user_id])
  end

  def active?(%__MODULE__{status: status}), do: status in [:queued, :running]
end
