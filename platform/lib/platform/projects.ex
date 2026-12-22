defmodule Platform.Projects do
  @moduledoc """
  The Projects context.
  """

  import Ecto.Query, warn: false
  alias Platform.Projects.{ProjectAttribute, ProjectAttributeGroup}
  alias Platform.Repo

  alias Platform.Projects.Project
  alias Platform.Accounts
  alias Platform.Permissions

  use Memoize

  @doc """
  Returns the list of projects.

  ## Examples

      iex> list_projects()
      [%Project{}, ...]

  """
  def list_projects do
    Repo.all(Project |> preload_project_associations())
  end

  defp preload_project_associations(query) do
    query
    |> preload(memberships: [:user])
  end

  defmemo list_projects_for_user(%Accounts.User{} = user), expires_in: 1000 do
    get_users_project_memberships(user)
    |> Enum.sort_by(
      &if(user.active_project_membership_id == &1.id,
        do: NaiveDateTime.local_now(),
        else: &1.updated_at
      ),
      {:desc, NaiveDateTime}
    )
    |> Enum.map(& &1.project)
  end

  @doc """
  Returns active projects where the viewer is both 1) added and 2) is more than
  a viewer.
  """
  defmemo list_editable_projects_for_user(%Accounts.User{} = user), expires_in: 1000 do
    get_users_project_memberships(user)
    |> Enum.filter(fn pm -> pm.role != :viewer end)
    |> Enum.sort_by(
      &if(user.active_project_membership_id == &1.id,
        do: NaiveDateTime.local_now(),
        else: &1.updated_at
      ),
      {:desc, NaiveDateTime}
    )
    |> Enum.map(& &1.project)
    |> Enum.filter(& &1.active)
  end

  @doc """
  Gets a single project.

  Raises `Ecto.NoResultsError` if the Project does not exist.

  ## Examples

      iex> get_project!(123)
      %Project{}

      iex> get_project!(456)
      ** (Ecto.NoResultsError)

  """
  def get_project!(id), do: Repo.get!(Project |> preload_project_associations(), id)

  @doc """
  Gets a single project. Returns `nil` if the Project does not exist.

  ## Examples

      iex> get_project(123)
      %Project{}

      iex> get_project(456)
      nil
  """
  def get_project(""), do: nil
  def get_project("unset"), do: nil
  def get_project(nil), do: nil

  defmemo get_project(id), expires_in: 5000 do
    Repo.get(Project |> preload_project_associations(), id)
  end

  @doc """
  Creates a project. If the user is not nil, it will add the user as an owner of the project.

  ## Examples

      iex> create_project(%{field: value})
      {:ok, %Project{}}

      iex> create_project(%{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def create_project(attrs \\ %{}, user \\ nil, opts \\ []) do
    # Verify the user has permission to create
    unless is_nil(user) || Permissions.can_create_project?(user) do
      raise "User does not have permission to create a project"
    end

    result =
      %Project{}
      |> Project.changeset(attrs)
      |> Ecto.Changeset.put_embed(
        :attributes,
        Keyword.get(opts, :default_attributes, ProjectAttribute.default_attributes())
      )
      |> Repo.insert()

    # If the user is not nil, add them as an owner of the project
    case result do
      {:ok, project} ->
        if not is_nil(user) do
          create_project_membership(%{
            project_id: project.id,
            username: user.username,
            role: :owner
          })
        end

        {:ok, project}

      {:error, changeset} ->
        {:error, changeset}
    end
  end

  @doc """
  Updates a project. `project` may be stale: options that were added to its
  attributes since it was loaded are kept, unless `attrs` explicitly removes them.

  ## Examples

      iex> update_project(project, %{field: new_value})
      {:ok, %Project{}}

      iex> update_project(project, %{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def update_project(%Project{} = project, attrs, user \\ nil) do
    # Verify the user has permission to edit the project
    unless is_nil(user) || Permissions.can_edit_project_metadata?(user, project) do
      raise "User does not have permission to edit this project"
    end

    project
    |> Project.changeset(attrs)
    |> update_attributes()
  end

  @doc """
  Marks a project as inactive.
  """
  def update_project_active(%Project{} = project, is_active, user \\ nil) do
    unless is_nil(user) or Permissions.can_change_project_active_status?(user, project) do
      raise "User does not have permission to change the active status of this project"
    end

    project
    |> Project.active_changeset(%{active: is_active})
    |> Repo.update()
  end

  @doc """
  Deletes an embedded custom project attribute. Checks user permission.

  ## Examples

      iex> delete_project_attribute(project, "existing_id")
      {:ok, %Project{}}

      iex> delete_project_attribute(project, "non_existing_id")
      {:error, %Ecto.Changeset{}}
  """
  def delete_project_attribute(%Project{} = project, id, user \\ nil) do
    # Verify the user has permission to edit the project
    unless is_nil(user) || Permissions.can_edit_project_metadata?(user, project) do
      raise "User does not have permission to edit this project"
    end

    # Verify the attribute exists
    unless Enum.any?(project.attributes, fn attr -> attr.id == id end) do
      raise "Attribute does not exist"
    end

    # Delete the attribute
    change_project(project)
    |> Ecto.Changeset.put_embed(
      :attributes,
      project.attributes
      |> Enum.map(fn attr ->
        if attr.id == id or to_string(attr.decorator_for) == to_string(id) do
          ProjectAttribute.changeset(attr) |> Map.put(:action, :delete)
        else
          attr
        end
      end)
    )
    |> update_attributes()
  end

  @doc """
  Deletes an embedded custom project attribute group. Checks user permission.

  ## Examples

      iex> delete_project_attribute_group(project, "existing_id")
      {:ok, %Project{}}

      iex> delete_project_attribute_group(project, "non_existing_id")
      {:error, %Ecto.Changeset{}}
  """
  def delete_project_attribute_group(%Project{} = project, id, user \\ nil) do
    # Verify the user has permission to edit the project
    unless is_nil(user) || Permissions.can_edit_project_metadata?(user, project) do
      raise "User does not have permission to edit this project"
    end

    # Verify the attribute exists
    unless Enum.any?(project.attribute_groups, fn g -> g.id == id end) do
      raise "Attribute does not exist"
    end

    # Delete the attribute
    change_project(project)
    |> Ecto.Changeset.put_embed(
      :attribute_groups,
      project.attribute_groups
      |> Enum.map(fn g ->
        if g.id == id do
          ProjectAttributeGroup.changeset(g) |> Map.put(:action, :delete)
        else
          g
        end
      end)
    )
    |> Repo.update()
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for tracking project changes.

  ## Examples

      iex> change_project(project)
      %Ecto.Changeset{data: %Project{}}

  """
  def change_project(%Project{} = project, attrs \\ %{}) do
    Project.changeset(project, attrs)
  end

  alias Platform.Projects.ProjectMembership

  defp preload_project_memberships(query) do
    query
    |> preload([:user, :project])
  end

  @doc """
  Returns the list of project_memberships.

  ## Examples

      iex> list_project_memberships()
      [%ProjectMembership{}, ...]

  """
  def list_project_memberships do
    Repo.all(ProjectMembership)
  end

  @doc """
  Gets a single project_membership.

  Raises `Ecto.NoResultsError` if the Project membership does not exist.

  ## Examples

      iex> get_project_membership!(123)
      %ProjectMembership{}

      iex> get_project_membership!(456)
      ** (Ecto.NoResultsError)

  """
  def get_project_membership!(id),
    do: Repo.get!(ProjectMembership |> preload_project_memberships(), id)

  @doc """
  Gets a single project_membership by the user and project.
  """
  def get_project_membership_by_user_and_project(%Accounts.User{} = user, %Project{} = project),
    do: get_project_membership_by_user_and_project_id(user, project.id)

  def get_project_membership_by_user_and_project(_, _), do: nil

  def get_project_membership_by_user_and_project_id(_, nil), do: nil

  def get_project_membership_by_user_and_project_id(_, ""), do: nil

  def get_project_membership_by_user_and_project_id(%Accounts.User{} = user, project_id) do
    get_project_membership_by_user_id_and_project_id(user.id, project_id)
  end

  defmemo get_project_membership_by_user_id_and_project_id(user_id, project_id), expires_in: 5000 do
    if Accounts.get_auto_account().id == user_id do
      %ProjectMembership{
        user_id: user_id,
        project_id: project_id,
        role: :manager
      }
    else
      Enum.find(get_project_memberships_by_user_id(user_id), fn pm ->
        pm.project_id == project_id
      end)
    end
  end

  defmemo get_project_memberships_by_user_id(user_id), expires_in: 5000 do
    Repo.all(
      ProjectMembership
      |> preload_project_memberships()
      |> Ecto.Query.where(user_id: ^user_id)
    )
  end

  @doc """
  Gets the project relationships for a given project.
  """
  def get_project_memberships(%Project{} = project) do
    Repo.all(
      from(pm in (ProjectMembership |> preload_project_memberships()),
        where: pm.project_id == ^project.id
      )
    )
  end

  @doc """
  Gets the project memberships for a user.
  """
  defmemo get_users_project_memberships(%Accounts.User{} = user), expires_in: 1000 do
    Repo.all(
      from(pm in (ProjectMembership |> preload_project_memberships()),
        where: pm.user_id == ^user.id
      )
    )
  end

  @doc """
  Creates a project_membership.

  ## Examples

      iex> create_project_membership(%{field: value})
      {:ok, %ProjectMembership{}}

      iex> create_project_membership(%{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def create_project_membership(attrs \\ %{}) do
    %ProjectMembership{}
    |> ProjectMembership.changeset(attrs)
    |> Repo.insert()
    |> case do
      {:ok, val} -> {:ok, Repo.preload(val, [:user, :project])}
      v -> v
    end
  end

  @doc """
  Get the users for a project.

  Options:

  * `:exclude_roles` - A list of roles to exclude from the results.
  """
  def get_project_users(%Project{} = project, opts \\ []) do
    exclude_roles = Keyword.get(opts, :exclude_roles, [])

    Repo.all(
      from(pm in (ProjectMembership |> preload_project_memberships()),
        where: pm.project_id == ^project.id and pm.role not in ^exclude_roles
      )
    )
    |> Enum.map(fn pm -> pm.user end)
  end

  @doc """
  Updates a project_membership.

  ## Examples

      iex> update_project_membership(project_membership, %{field: new_value})
      {:ok, %ProjectMembership{}}

      iex> update_project_membership(project_membership, %{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def update_project_membership(%ProjectMembership{} = project_membership, attrs, opts \\ []) do
    project_membership
    |> ProjectMembership.changeset(attrs, opts)
    |> Repo.update()
    |> case do
      {:ok, val} -> {:ok, Repo.preload(val, [:user, :project])}
      v -> v
    end
  end

  @doc """
  Deletes a project_membership.

  ## Examples

      iex> delete_project_membership(project_membership)
      {:ok, %ProjectMembership{}}

      iex> delete_project_membership(project_membership)
      {:error, %Ecto.Changeset{}}

  """
  def delete_project_membership(%ProjectMembership{} = project_membership) do
    Repo.delete(project_membership)
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for tracking project_membership changes.

  ## Examples

      iex> change_project_membership(project_membership)
      %Ecto.Changeset{data: %ProjectMembership{}}

  """
  def change_project_membership(
        %ProjectMembership{} = project_membership,
        attrs \\ %{},
        opts \\ []
      ) do
    ProjectMembership.changeset(project_membership, attrs, opts)
  end

  @doc """
  Clones the *content* of a given project, but not its members. Deleted incidents will not be copied.

  This is currently used for creating the "starter" project for new users.

  Cloning involves:

  * Creating a new project with the same name, slug, and description
  * Cloning all the project's incidents
    * For each incident, cloning all the incident's updates and media versions
  """
  def clone_project(%Project{} = project) do
    {:ok, new_project} =
      create_project(
        %{
          name: project.name,
          code: project.code,
          description: project.description,
          color: project.color
        },
        nil,
        default_attributes: project.attributes |> Enum.map(&Map.put(&1, :id, nil))
      )

    # Clone all the non-deleted media
    {query, opts} =
      Platform.Material.MediaSearch.changeset(%{project_id: project.id})
      |> Platform.Material.MediaSearch.search_query()

    for media <-
          Platform.Material.query_media(query, opts) do
      {:ok, _} = Platform.Material.clone_media(media, new_project)
    end

    {:ok, new_project}
  end

  def create_onboarding_project_for_user(%Accounts.User{} = user) do
    with onboarding_project_id when not is_nil(onboarding_project_id) <-
           System.get_env("ONBOARDING_PROJECT_ID"),
         onboarding_project when not is_nil(onboarding_project) <-
           get_project(onboarding_project_id) do
      # First, clone the project
      {:ok, new_project} = clone_project(onboarding_project)

      # Second, add the user to the project
      {:ok, _} =
        create_project_membership(%{
          username: user.username,
          project_id: new_project.id,
          role: :owner
        })

      {:ok, new_project}
    else
      err ->
        {:error, "Could not create onboarding project for user #{user.username}", err}
    end
  end

  @doc """
  Returns the project attributes for a given project. Includes only the enabled
  attributes, including decorator attributes.
  """
  def get_project_attributes(%Project{} = project) do
    project.attributes
    |> Enum.filter(& &1.enabled)
    |> Enum.map(&ProjectAttribute.to_attribute/1)
  end

  @doc """
  Get the options currently stored for the given project attribute, straight from
  the database (unlike `get_project/1`, which is memoized). Returns `nil` if the
  project or the attribute doesn't exist.
  """
  def get_stored_attribute_options(project_id, attribute_id) do
    with %Project{} = project <- Repo.get(Project, project_id),
         %ProjectAttribute{} = attribute <-
           Enum.find(project.attributes, &(&1.id == attribute_id)) do
      attribute.options || []
    end
  end

  @doc """
  Add values to the stored vocabulary of the project's attributes. Must be called
  in the same transaction that writes the values to an incident (see
  `Attribute.absorb_on_write/3`).

  Attributes that allow user-defined options keep a durable list of every value
  that has been used, so a value survives even after the last incident using it
  drops it. The vocabulary only grows here; removing a value is a deliberate act
  by an owner in the project's settings.

  Takes a list of `{attribute_id, required, optional}`. The `required` values must
  all end up as valid options: if one can't, nothing is stored and we return
  `{:error, {attribute_id, reason, values}}`, where the reason is `:closed`,
  `:too_long`, or `:full`. The `optional` values are stored if they fit. Returns
  `:ok` otherwise.
  """
  def absorb_attribute_values(_project_id, []), do: :ok
  def absorb_attribute_values(nil, _entries), do: :ok

  def absorb_attribute_values(project_id, entries) do
    query = from(p in Project, where: p.id == ^project_id)

    # Most writes only use existing options, so check without a lock first. This
    # reads the database, not the memoized project, which might be stale.
    case plan_absorption(Repo.one(query), entries) do
      {:ok, additions} when additions == %{} ->
        :ok

      {:ok, _} ->
        # Lock the row: concurrent incident edits would otherwise read-modify-write
        # the same embedded attribute list and silently drop each other's values.
        # It's one row (and one lock) for all the attributes, so there's no lock
        # ordering to get wrong.
        project = query |> lock_project() |> Repo.one()

        with {:ok, additions} <- plan_absorption(project, entries) do
          if additions != %{}, do: add_options!(project, additions)
          :ok
        end

      error ->
        error
    end
  end

  # Not `FOR UPDATE`: that conflicts with the `FOR KEY SHARE` lock that inserting an
  # incident takes on its project, so two transactions that have each inserted an
  # incident would deadlock.
  defp lock_project(query), do: lock(query, "FOR NO KEY UPDATE")

  # Determine which of the values need to be added to which attribute's options.
  defp plan_absorption(nil, _entries), do: {:ok, %{}}

  defp plan_absorption(%Project{} = project, entries) do
    Enum.reduce_while(entries, {:ok, %{}}, fn {id, required, optional}, {:ok, additions} ->
      attribute = Enum.find(project.attributes, &(&1.id == id))
      existing = if is_nil(attribute), do: [], else: attribute.options || []

      cond do
        is_nil(attribute) ->
          {:cont, {:ok, additions}}

        not attribute.allow_user_defined_options ->
          case Enum.uniq(required) -- existing do
            [] -> {:cont, {:ok, additions}}
            invalid -> {:halt, {:error, {id, :closed, invalid}}}
          end

        true ->
          {storable, unstorable} =
            Enum.split_with(
              Enum.uniq(required ++ optional) -- existing,
              &(is_binary(&1) and String.length(&1) <= ProjectAttribute.max_option_length())
            )

          room = max(ProjectAttribute.max_options() - length(existing), 0)
          {new, overflow} = Enum.split(storable, room)

          cond do
            Enum.any?(unstorable, &(&1 in required)) ->
              {:halt, {:error, {id, :too_long, Enum.filter(unstorable, &(&1 in required))}}}

            Enum.any?(overflow, &(&1 in required)) ->
              {:halt, {:error, {id, :full, Enum.filter(overflow, &(&1 in required))}}}

            new == [] ->
              {:cont, {:ok, additions}}

            true ->
              {:cont, {:ok, Map.put(additions, id, new)}}
          end
      end
    end)
  end

  defp add_options!(%Project{} = project, additions) do
    # Note: these must be changesets, not modified structs. `put_embed` runs
    # structs through `Ecto.Changeset.change/1`, which treats them as data rather
    # than changes, so a struct edit persists nothing.
    updated =
      Enum.map(project.attributes, fn a ->
        Ecto.Changeset.change(a, options: (a.options || []) ++ Map.get(additions, a.id, []))
      end)

    project
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.put_embed(:attributes, updated)
    |> Repo.update!()
  end

  # Persist a changeset that might rewrite the project's attributes. They're a
  # single JSON column, so writing them writes *every* attribute's options as they
  # were when `changeset.data` was loaded, which might be long ago (e.g., when the
  # settings page was opened). To not lose what has been added since, we apply
  # what the changeset does to the options to what's in the database now.
  defp update_attributes(%Ecto.Changeset{changes: %{attributes: _}, valid?: true} = changeset) do
    Repo.transaction(fn ->
      current =
        from(p in Project, where: p.id == ^changeset.data.id) |> lock_project() |> Repo.one!()

      case changeset |> merge_attributes(current) |> Repo.update() do
        {:ok, project} -> project
        {:error, changeset} -> Repo.rollback(changeset)
      end
    end)
  end

  defp update_attributes(%Ecto.Changeset{} = changeset), do: Repo.update(changeset)

  defp merge_attributes(%Ecto.Changeset{} = changeset, %Project{} = current) do
    loaded = Map.new(changeset.data.attributes, &{&1.id, &1.options || []})
    stored = Map.new(current.attributes, &{&1.id, &1.options || []})

    merged =
      Enum.map(changeset.changes.attributes, fn attribute ->
        id = Ecto.Changeset.get_field(attribute, :id)

        if attribute.action in [:delete, :replace] or not Map.has_key?(stored, id) do
          attribute
        else
          merge_options(attribute, Map.get(loaded, id, []), stored[id])
        end
      end)

    # Attributes that were created since would otherwise be deleted.
    submitted_ids = Enum.map(merged, &Ecto.Changeset.get_field(&1, :id))

    created =
      current.attributes
      |> Enum.reject(&(Map.has_key?(loaded, &1.id) or &1.id in submitted_ids))
      |> Enum.map(&(Ecto.Changeset.change(&1) |> Map.put(:action, :insert)))

    %{
      changeset
      | changes: Map.put(changeset.changes, :attributes, merged ++ created),
        valid?: Enum.all?(merged, & &1.valid?)
    }
  end

  # A three-way merge: keep the submitted options (and their order), except those
  # that were removed since `loaded`, and add those that were added since.
  defp merge_options(attribute, loaded, stored) do
    submitted = Ecto.Changeset.get_field(attribute, :options) || []

    options =
      Enum.reject(submitted, &(&1 in loaded and &1 not in stored)) ++
        Enum.reject(stored, &(&1 in loaded or &1 in submitted))

    attribute = Ecto.Changeset.force_change(attribute, :options, options)

    if length(options) > ProjectAttribute.max_options() and
         Enum.any?(options, &(&1 not in stored)) do
      Ecto.Changeset.add_error(
        attribute,
        :options,
        "You may provide at most #{ProjectAttribute.max_options()} options, but there would be #{length(options)}, including values that were added since you opened this page."
      )
    else
      attribute
    end
  end
end
