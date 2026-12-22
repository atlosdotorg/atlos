defmodule Platform.Updates do
  @moduledoc """
  The Updates context.
  """

  import Ecto.Query, warn: false
  alias Platform.Material.Attribute
  alias Platform.Repo

  alias Platform.Utils
  alias Platform.Updates.Update
  alias Platform.Material.Media
  alias Platform.Material.MediaVersion
  alias Platform.Accounts.User
  alias Platform.Material
  alias Platform.Accounts
  alias Platform.API.APIToken

  @doc """
  Returns the list of updates.

  ## Examples

      iex> list_updates()
      [%Update{}, ...]

  """
  def list_updates(opts \\ []) do
    query = Update |> preload_fields()

    query =
      if Keyword.get(opts, :inserted_after) do
        query |> where([u], u.inserted_at > ^opts[:inserted_after])
      else
        query
      end

    Repo.all(query)
  end

  @doc """
  Summarizes the updates posted after the given time: how many there were, how many users and
  incidents were involved, and the projects they were in.
  """
  def activity_statistics(inserted_after) do
    recent = from(u in Update, where: u.inserted_at > ^inserted_after)

    counts =
      from(u in recent,
        select: %{
          updates: count(),
          # Updates without a user (i.e., those made via the API) collectively count as one user
          users:
            count(u.user_id, :distinct) +
              fragment("(CASE WHEN bool_or(? IS NULL) THEN 1 ELSE 0 END)", u.user_id),
          incidents: count(u.media_id, :distinct)
        }
      )
      |> Repo.one()

    media_ids = from(u in recent, distinct: true, select: u.media_id)
    project_ids = from(m in Media, where: m.id in subquery(media_ids), select: m.project_id)

    projects =
      from(p in Platform.Projects.Project,
        where: p.id in subquery(project_ids),
        order_by: [asc: p.name, asc: p.id]
      )
      |> Repo.all()

    Map.put(counts, :projects, projects)
  end

  def preload_fields(queryable) do
    queryable
    |> preload([
      :user,
      :media_version,
      :api_token,
      media: [:project]
    ])
  end

  @doc """
  Create a text search query for updates, to be passed to query_updates_paginated/2.
  """
  def text_search(search_terms, queryable \\ Update) do
    if !is_nil(search_terms) and String.length(search_terms) > 0 do
      Utils.text_search(search_terms, queryable)
    else
      queryable
    end
  end

  @doc """
  Query the updates, paginated. Preloads user, media, and media_version, unless the `:preload`
  option is false.
  """
  def query_updates_paginated(query \\ Update, opts \\ []) do
    applied_options = Keyword.merge([limit: 50, include_total_count: false], opts)

    query
    |> then(fn q -> if Keyword.get(opts, :preload, true), do: preload_fields(q), else: q end)
    |> order_by(desc: :inserted_at)
    # Fallback for null/equal values
    |> order_by(desc: :id)
    |> Repo.paginate(applied_options)
  end

  @doc """
  Gets a single update. Preloads user, media, and media_version.

  Raises `Ecto.NoResultsError` if the Update does not exist.

  ## Examples

      iex> get_update!(123)
      %Update{}

      iex> get_update!(456)
      ** (Ecto.NoResultsError)

  """
  def get_update!(id), do: Repo.get!(Update |> preload_fields(), id)

  @doc """
  Insert the given Update changeset. Helpful to use in conjunction with the dynamic changeset
  generation functions (e.g., `change_from_attribute_changeset`). Will also generate notifications.
  """
  def create_update_from_changeset(%Ecto.Changeset{data: %Update{} = _} = changeset) do
    res = changeset |> Repo.insert()

    case res do
      {:ok, update} ->
        Platform.Notifications.create_notifications_from_update(update)
        Material.broadcast_media_updated(update.media_id)

      _ ->
        nil
    end

    res
  end

  @doc """
  Update the given update using the changeset.
  """
  def update_update_from_changeset(%Ecto.Changeset{data: %Update{} = _} = changeset) do
    changeset |> Repo.update()
  end

  @doc """
  Deletes a update.

  ## Examples

      iex> delete_update(update)
      {:ok, %Update{}}

      iex> delete_update(update)
      {:error, %Ecto.Changeset{}}

  """
  def delete_update(%Update{} = update) do
    Repo.delete(update)
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for tracking update changes.

  ## Examples

      iex> change_update(update)
      %Ecto.Changeset{data: %Update{}}

  """
  def change_update(update, media, user, attrs \\ %{})

  def change_update(%Update{} = update, %Media{} = media, %User{} = user, attrs) do
    Update.changeset(update, attrs, media, user: user)
  end

  def change_update(%Update{} = update, %Media{} = media, %APIToken{} = api_token, attrs) do
    Update.changeset(update, attrs, media, api_token: api_token)
  end

  @doc """
  Returns the key under which the value of the attribute will be stored in change JSON records (old value, new value, etc.)
  """
  def key_for_attribute(%Attribute{} = attr) do
    cond do
      attr.schema_field == :project_attributes ->
        attr.name

      true ->
        attr.schema_field |> to_string()
    end
  end

  def value_for_attribute(%Attribute{} = attr, %Ecto.Changeset{} = changeset) do
    cond do
      attr.schema_field == :project_attributes ->
        Ecto.Changeset.get_field(changeset, :project_attributes)
        |> Enum.find(%{value: nil}, &(&1.id == attr.name))
        |> Map.get(:value)

      # For multi-user attributes, we need to extract the user IDs from the
      # changeset; we assume these kinds of attributes work via some kind of
      # "through" model with a `user_id` column
      attr.type == :multi_users ->
        Ecto.Changeset.get_field(changeset, attr.schema_field)
        |> Enum.map(& &1.user_id)

      true ->
        Ecto.Changeset.get_field(changeset, attr.schema_field)
    end
  end

  def value_for_attribute(%Attribute{} = attr, %Media{} = media) do
    cond do
      attr.schema_field == :project_attributes ->
        Map.get(media, :project_attributes, [])
        |> Enum.find(%{value: nil}, &(&1.id == attr.name))
        |> Map.get(:value)

      # For multi-user attributes, we need to extract the user IDs from the
      # changeset; we assume these kinds of attributes work via some kind of
      # "through" model with a `user_id` column
      attr.type == :multi_users ->
        Map.get(media, attr.schema_field)
        |> Enum.map(&Map.get(&1, :user_id))

      true ->
        Map.get(media, attr.schema_field)
    end
  end

  defp _change_from_attributes_changeset(
         %Media{} = media,
         attributes,
         changeset,
         attrs,
         opts
       ) do
    # We add the _combined field so that it's unambiguous when a dict represents a collection of schema fields changing
    old_value =
      attributes
      |> Enum.map(&{key_for_attribute(&1), value_for_attribute(&1, media)})
      |> Map.new()
      |> Map.put("_combined", true)
      |> Jason.encode!()

    new_value =
      attributes
      |> Enum.map(&{key_for_attribute(&1), value_for_attribute(&1, changeset)})
      |> Map.new()
      |> Map.put("_combined", true)
      |> Jason.encode!()

    change_update(
      %Update{},
      media,
      if Keyword.get(opts, :user, nil) do
        Keyword.get(opts, :user)
      else
        Keyword.get(opts, :api_token)
      end,
      attrs
      |> Map.put("old_value", old_value)
      |> Map.put("new_value", new_value)
      |> Map.put("modified_attribute", hd(attributes).name |> to_string())
      |> Map.put("type", :update_attribute)
    )
  end

  @doc """
  Helper API function that takes attributes change information and uses it to create an Update changeset. Requires 'explanation' to be in attrs. The change is recorded as belonging to the head of `attributes`; all other attributes should be children of the first element.
  """
  def change_from_attributes_changeset(
        media,
        attributes,
        actor,
        changeset,
        attrs \\ %{}
      )

  def change_from_attributes_changeset(
        %Media{} = media,
        attributes,
        %APIToken{} = token,
        changeset,
        attrs
      ),
      do: _change_from_attributes_changeset(media, attributes, changeset, attrs, api_token: token)

  def change_from_attributes_changeset(
        %Media{} = media,
        attributes,
        %User{} = user,
        changeset,
        attrs
      ),
      do: _change_from_attributes_changeset(media, attributes, changeset, attrs, user: user)

  @doc """
  Helper API function that takes comment information and uses it to create an Update changeset. Requires 'explanation' to be in attrs.
  """
  def change_from_comment(media, user, attrs \\ %{})

  def change_from_comment(%Media{} = media, %User{} = user, attrs) do
    change_update(
      %Update{},
      media,
      user,
      attrs
      |> Map.put("type", :comment)
    )
    # Verify that _either_ files have been uploaded _or_ an explanation has been provided
    |> then(fn cs ->
      if (Ecto.Changeset.get_field(cs, :attachments) || []) == [] and
           is_nil(Ecto.Changeset.get_field(cs, :explanation)) do
        Ecto.Changeset.add_error(cs, :explanation, "A comment or file upload is required to post")
      else
        cs
      end
    end)
    |> Ecto.Changeset.validate_length(:explanation, min: 1, max: 10000)
  end

  def change_from_comment(%Media{} = media, %APIToken{} = token, attrs) do
    change_update(
      %Update{},
      media,
      token,
      attrs
      |> Map.put("type", :comment)
    )
    |> Ecto.Changeset.validate_required([:explanation], message: "A comment is required to post")
    |> Ecto.Changeset.validate_length(:explanation, min: 1, max: 10000)
  end

  @doc """
  Helper API function that takes attribute change information and uses it to create an Update changeset. Requires 'explanation' to be in attrs.
  """
  def change_from_media_creation(%Media{} = media, %_{} = user_or_token)
      when is_struct(user_or_token, User) or is_struct(user_or_token, APIToken) do
    change_update(
      %Update{},
      media,
      user_or_token,
      %{"type" => :create}
    )
  end

  @doc """
  Helper API function that takes attribute change information and uses it to create an Update changeset.
  """
  def change_from_media_deletion(%Media{} = media, %User{} = user) do
    change_update(
      %Update{},
      media,
      user,
      %{
        "type" => :delete
      }
    )
  end

  @doc """
  Helper API function that takes attribute change information and uses it to create an Update changeset.
  """
  def change_from_media_undeletion(%Media{} = media, %User{} = user) do
    change_update(
      %Update{},
      media,
      user,
      %{
        "type" => :undelete
      }
    )
  end

  @doc """
  Helper API function that takes attribute change information and uses it to create an Update changeset.
  """
  def change_from_media_version_upload(
        %Media{} = media,
        user_or_token,
        %MediaVersion{} = version,
        attrs
      ) do
    change_update(
      %Update{},
      media,
      user_or_token,
      %{
        "type" => :upload_version,
        "media_version_id" => version.id,
        "explanation" => Map.get(attrs, "explanation")
      }
    )
  end

  @doc """
  Get the non-hidden updates associated with the given media.
  """
  def get_updates_for_media(media, exclude_hidden \\ false) do
    query =
      from(u in Update,
        where: u.media_id == ^media.id,
        order_by: [asc: u.inserted_at]
      )
      |> preload_fields()

    Repo.all(if exclude_hidden, do: query |> where([u], not u.hidden), else: query)
  end

  @doc """
  Get the updates associated with the given user.

  Options:
  - limit: maximum number of updates to return
  - exclude_hidden: whether to exclude updates marked as hidden
  """
  def get_updates_by_user(user, opts) do
    query =
      from(u in Update,
        where: u.user_id == ^user.id,
        order_by: [desc: u.inserted_at],
        limit: ^Keyword.get(opts, :limit, nil)
      )
      |> preload_fields()

    Repo.all(
      if Keyword.get(opts, :exclude_hidden, false),
        do: query |> where([u], not u.hidden),
        else: query
    )
  end

  @doc """
  Gets most recent update for the given user, associated with media that is part of the optional provided project.

  Options:
  - %Project{} = project
  """
  def most_recent_update_by_user(%User{} = user, opts \\ []) do
    query =
      from(u in Update,
        where: u.user_id == ^user.id,
        join: m in assoc(u, :media),
        order_by: [desc: u.inserted_at],
        limit: 1
      )
      |> preload_fields()

    query =
      case Keyword.get(opts, :project) do
        nil -> query
        project -> query |> where([_u, m], m.project_id == ^project.id)
      end

    Repo.one(query)
  end

  @doc """
  Gets the total number of updates by the given user over the past year.
  Optionally filterable to a particular project.
  """
  def total_updates_by_user_over_time(%User{} = user, opts \\ []) do
    query =
      from(u in Update,
        where: u.user_id == ^user.id,
        join: m in assoc(u, :media),
        where: u.inserted_at >= fragment("now() - interval '1 year'")
      )

    query =
      case Keyword.get(opts, :project) do
        nil -> query
        project -> query |> where([_u, m], m.project_id == ^project.id)
      end

    data =
      query
      |> group_by([u], [fragment("date_trunc('day', ?)", u.inserted_at)])
      |> select([u], %{date: fragment("date_trunc('day', ?)", u.inserted_at), count: count(u.id)})
      |> order_by([u], asc: fragment("date_trunc('day', ?)", u.inserted_at))
      |> Repo.all()

    # Fill in all other dates in the past year as zeroes
    now = DateTime.utc_now()
    dates = Enum.map(0..365, fn date -> DateTime.add(now, -date, :day) end)

    Enum.reduce(dates, data, fn date, data ->
      if Enum.any?(data, fn d -> d.date == date end) do
        data
      else
        [%{date: date, count: 0} | data]
      end
    end)
  end

  @doc """
  Change the visibility (per the `hidden` field) of the given media.
  """
  def change_update_visibility(%Update{} = update, hidden) do
    Update.raw_changeset(update, %{hidden: hidden}, cast_sensitive_data: true)
  end

  @doc """
  Whether the given user has posted any updates (including hidden ones) on the media.
  """
  def has_interacted?(%Media{} = media, %User{} = user) do
    Repo.exists?(from(u in Update, where: u.media_id == ^media.id and u.user_id == ^user.id))
  end

  @doc """
  Optimistically subscribe the given user to the media if the user has no
  interactions with the media yet.
  """
  def subscribe_if_first_interaction(%Media{} = media, %User{} = user) do
    if is_list(media.updates) and
         Enum.empty?(media.updates |> Enum.filter(&(&1.user_id == user.id))) do
      Material.subscribe_user(media, user)
    else
      :no_action
    end
  end

  @doc """
  Helper function to easily post comments from the bot account.
  """
  def post_bot_comment(%Media{} = media, message) do
    bot_account = Accounts.get_auto_account()

    change_from_comment(media, bot_account, %{
      "explanation" => message
    })
    |> create_update_from_changeset()
  end

  @doc """
  Post a comment on behalf of the given API token.
  """
  def post_comment_from_api_token(%Media{} = media, %APIToken{} = token, message) do
    change_from_comment(media, token, %{
      "explanation" => message
    })
    |> create_update_from_changeset()
  end

  @doc """
  Loads the given media's most recent updates that are visible to the user, as a map from media ID to
  a list of updates (newest first). Use the `:restrict_to_user` option to only include updates made by
  the given user.
  """
  def get_latest_viewable_updates(media_list, user, count, opts \\ [])

  def get_latest_viewable_updates([], _user, _count, _opts), do: %{}

  def get_latest_viewable_updates(media_list, %User{} = user, count, opts) do
    # Whether hidden updates are visible depends on the user's role in each project. We load enough
    # hidden and non-hidden updates to cover either case, and leave the decision to `Permissions`.
    ranked =
      from(u in Update,
        where: u.media_id in ^Enum.map(media_list, & &1.id),
        select: %{
          id: u.id,
          rank:
            over(row_number(),
              partition_by: [u.media_id, u.hidden],
              order_by: [desc: u.inserted_at, desc: u.id]
            )
        }
      )
      |> then(fn query ->
        case Keyword.get(opts, :restrict_to_user) do
          nil -> query
          %User{id: author_id} -> where(query, [u], u.user_id == ^author_id)
        end
      end)

    media_by_id = Map.new(media_list, &{&1.id, &1})

    from(u in Update,
      join: r in subquery(ranked),
      on: r.id == u.id,
      where: r.rank <= ^count,
      order_by: [desc: u.inserted_at, desc: u.id],
      preload: [:user, :media_version, :api_token]
    )
    |> Repo.all()
    |> Enum.map(&%{&1 | media: media_by_id[&1.media_id]})
    |> Platform.Permissions.filter_to_viewable_updates(user)
    |> Enum.group_by(& &1.media_id)
    |> Map.new(fn {media_id, updates} -> {media_id, Enum.take(updates, count)} end)
  end

  @doc """
  Gets the total number of updates by the given user over the past 30 days.
  Returns an integer.
  """
  def get_total_updates_by_user_over_30d(%User{} = user) do
    query =
      from(u in Update,
        where: u.user_id == ^user.id,
        where: u.type != ^:comment,
        where: u.inserted_at >= fragment("now() - interval '30 days'"),
        select: count(u.id)
      )

    query
    |> Repo.one()
  end
end
