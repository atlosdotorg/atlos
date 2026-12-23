defmodule Platform.Material do
  @moduledoc """
  The Material context.
  """

  import Ecto.Query, warn: false
  alias Platform.Auditor
  alias Platform.Repo
  alias Platform.Projects
  alias Platform.Projects.Project
  require Logger
  use Memoize

  alias Phoenix.PubSub

  alias Platform.Material.Media
  alias Platform.Material.Attribute
  alias Platform.Material.MediaVersion
  alias Platform.Material.MediaSubscription
  require Platform.Material.MediaSearch, as: MediaSearch
  alias Platform.Utils
  alias Platform.Updates
  alias Platform.Accounts.User
  alias Platform.Uploads
  alias Platform.Accounts
  alias Platform.Permissions
  alias Platform.API.APIToken

  defp hydrate_media_query(query, opts \\ []) do
    query
    |> preload_media_versions()
    |> then(fn q ->
      # Many incidents have dozens of updates, so skip them if they won't be used
      if Keyword.get(opts, :preload_updates, true), do: preload_media_updates(q), else: q
    end)
    |> preload_media_project()
    |> preload_media_assignees()
    |> then(fn x ->
      case Keyword.get(opts, :for_user) do
        nil -> x
        user -> apply_user_fields(x, user, opts)
      end
    end)
  end

  defp load_media_color(query) do
    # Populate the `display_color` virtual attribute.
    query
    |> join(:left, [m], m in assoc(m, :project), as: :project)
    |> select_merge([m, project: p], %{display_color: p.color})
  end

  @doc """
  Returns the list of media. Will preload the versions and updates.

  ## Examples

      iex> list_media()
      [%Media{}, ...]

  """
  def list_media do
    Media
    |> hydrate_media_query()
    |> order_by(desc: :inserted_at)
    |> Repo.all()
    |> link_updates_to_media()
  end

  defp _query_media(query, opts) do
    # Helper function used to abstract behavior of the `query_media` functions. Options:
    # - for_user -- filter to data visible to the user, and populate this user's data into the response object (e.g., whether there is an unread notification, the user is subscribed, etc)
    # - limit_to_unread_notifications -- restrict to incidents with unread notifications
    # - limit_to_subscriptions -- restrict to incidents the user is subscribed to
    # - limit_to_assignments -- restrict to incidents the user is assigned to
    # - preload_updates -- set to false to not load the incidents' updates
    #
    # Note that these limiting fields will only be applied if :hydrate is not false.

    query
    |> then(fn q ->
      if Keyword.get(opts, :hydrate, true), do: hydrate_media_query(q, opts), else: q
    end)
    |> then(fn q ->
      if Keyword.get(opts, :include_deleted, false) do
        q
      else
        q |> where([m], not m.deleted)
      end
    end)
    |> maybe_filter_accessible_to_user(opts)
    |> load_media_color()
    |> order_by(desc: :inserted_at)
    |> offset(^Keyword.get(opts, :offset, 0))
  end

  @doc """
  Query the list of media. Will preload the versions and updates.
  """
  def query_media(query \\ Media, opts \\ []) do
    _query_media(query, opts)
    |> Repo.all()
    |> link_updates_to_media()
  end

  @doc """
  Lists the `{media_id, project_id}` pairs of the media that `query_media/2` would return, in the same order.
  """
  def query_media_and_project_ids(query \\ Media, opts \\ []) do
    _query_media(query, Keyword.put(opts, :hydrate, false))
    |> exclude(:select)
    |> select([m], {m.id, m.project_id})
    |> Repo.all()
  end

  @doc """
  Lazily loads the media with the given IDs (in order), a batch at a time, so that callers can
  process a very large number of incidents without holding all of them in memory. Accepts the same
  options as `query_media/2`. Media that no longer match the options are skipped.
  """
  def stream_media_by_ids(ids, opts \\ []) do
    ids
    |> Stream.chunk_every(100)
    |> Stream.flat_map(fn batch ->
      media =
        from(m in Media, where: m.id in ^batch)
        |> query_media(opts)
        |> Map.new(&{&1.id, &1})

      for id <- batch, item = media[id], do: item
    end)
  end

  @doc """
  Encodes the projects of the given media to JSON ahead of time. The JSON representation of an
  incident includes its whole project, which would otherwise be encoded again for every incident.
  """
  def preencode_projects(media) when is_list(media) do
    {media, _} =
      Enum.map_reduce(media, %{}, fn
        %Media{project: %Project{id: id} = project} = item, encoded ->
          encoded = Map.put_new_lazy(encoded, id, fn -> Project.preencode(project) end)
          {%{item | project: encoded[id]}, encoded}

        item, encoded ->
          {item, encoded}
      end)

    media
  end

  @doc """
  Query the list of media, paginated. Will preload the versions and updates. Behavior otherwise the same as query_media/1.
  """
  def query_media_paginated(query \\ Media, opts \\ []) do
    _query_media(query, opts)
    # Fallback for null/equal values
    |> order_by(desc: :id)
    |> Repo.paginate(opts)
    |> link_updates_to_media()
  end

  @doc """
  Query the list of media but only select data that is relevant for the map view.
  """
  def query_media_map_data(query \\ Media, opts \\ []) do
    _query_media(query, Keyword.put(opts, :hydrate, false))
    |> exclude(:select)
    |> select([m, project: p], %{
      id: m.id,
      slug: m.slug,
      status: m.attr_status,
      geolocation: m.attr_geolocation,
      project_id: m.project_id,
      display_color: p.color
    })
    |> limit(^Keyword.get(opts, :limit, 100_000))
    # Note: Changed from Repo.query() to Repo.all()
    |> Repo.all()
  end

  @doc """
  Get recently updated media, based on the most recent Update (including comments). Supports pagination via the `offset` and `limit` options.
  """
  def get_recently_updated_media_paginated(opts \\ []) do
    opts |> list_recently_updated_media_ids() |> get_recently_updated_media_by_ids(opts)
  end

  # How many of the latest updates `list_recently_updated_media_ids/1` considers; `nil` is all of them
  @recent_update_windows [1_000, 20_000, nil]

  @doc """
  Like `get_recently_updated_media_paginated/1`, but only returns a list of `{media_id, last_update_time}`.
  """
  def list_recently_updated_media_ids(opts \\ []) do
    needed = Keyword.get(opts, :offset, 0) + Keyword.get(opts, :limit, 25)

    # The most recent updates usually include enough incidents, so there's no need to go through every
    # update ever made. An incident's position only depends on its latest update, so whatever we find
    # by only considering updates after some time is exactly the start of the full list. If it's too
    # short, look further back.
    @recent_update_windows
    |> Enum.filter(&(is_nil(&1) or &1 > needed))
    |> Enum.reduce_while(nil, fn window, _ ->
      cutoff = window && nth_latest_update_time(window, opts)
      results = opts |> recently_updated_media_ids_query(cutoff) |> Repo.all()

      if is_nil(cutoff) or length(results) >= needed do
        {:halt, results |> Enum.drop(Keyword.get(opts, :offset, 0))}
      else
        {:cont, nil}
      end
    end)
  end

  # The time of the user's `n`th latest update (or anyone's), or nil if there aren't that many
  defp nth_latest_update_time(n, opts) do
    from(u in Platform.Updates.Update,
      order_by: [desc: u.inserted_at],
      offset: ^n,
      limit: 1,
      select: u.inserted_at
    )
    |> restrict_updates_query_to_user(Keyword.get(opts, :restrict_to_user))
    |> Repo.one()
  end

  defp restrict_updates_query_to_user(query, nil), do: query
  defp restrict_updates_query_to_user(query, user), do: where(query, [u], u.user_id == ^user.id)

  # `apply_user_fields/3` already applies these limits, but it's much faster to ignore the updates of
  # all other incidents to begin with.
  defp restrict_updates_query_to_users_media(query, nil, _opts), do: query

  defp restrict_updates_query_to_users_media(query, %User{} = user, opts) do
    [
      limit_to_unread_notifications:
        from(n in Platform.Notifications.Notification,
          where: n.user_id == ^user.id and not n.read and not is_nil(n.media_id),
          select: n.media_id
        ),
      limit_to_subscriptions:
        from(s in Platform.Material.MediaSubscription,
          where: s.user_id == ^user.id,
          select: s.media_id
        ),
      limit_to_assignments:
        from(a in Platform.Material.MediaAssignment,
          where: a.user_id == ^user.id,
          select: a.media_id
        )
    ]
    |> Enum.filter(fn {option, _} -> Keyword.get(opts, option, false) end)
    |> Enum.reduce(query, fn {_, media_ids}, q ->
      where(q, [u], u.media_id in subquery(media_ids))
    end)
  end

  defp recently_updated_media_ids_query(opts, cutoff) do
    project_id = Keyword.get(opts, :restrict_to_project_id)

    # Aggregate the most recent (matching) update per media first, so that we sort and limit
    # ~one row per media instead of window-functioning over every (media x update) pair.
    latest_updates =
      from(u in Platform.Updates.Update,
        group_by: u.media_id,
        select: %{media_id: u.media_id, last_update_time: max(u.inserted_at)}
      )
      |> restrict_updates_query_to_user(Keyword.get(opts, :restrict_to_user))
      |> then(fn q -> if is_nil(cutoff), do: q, else: where(q, [u], u.inserted_at > ^cutoff) end)
      |> restrict_updates_query_to_users_media(Keyword.get(opts, :for_user), opts)
      |> then(fn q ->
        if is_nil(project_id),
          do: q,
          else:
            join(q, :inner, [u], m in Media,
              on: m.id == u.media_id and m.project_id == ^project_id
            )
      end)

    limit = Keyword.get(opts, :offset, 0) + Keyword.get(opts, :limit, 25)

    Media
    |> join(:inner, [m], l in subquery(latest_updates), on: l.media_id == m.id, as: :latest)
    |> apply_user_fields(Keyword.get(opts, :for_user), opts)
    |> _query_media(opts |> Keyword.put(:hydrate, false) |> Keyword.delete(:offset))
    |> exclude(:select)
    |> exclude(:order_by)
    |> order_by([m, latest: l], desc: l.last_update_time, desc: m.id)
    |> limit(^limit)
    |> select([m, latest: l], {m.id, l.last_update_time})
  end

  @doc """
  Loads the media for the result of `list_recently_updated_media_ids/1`, in the same order.
  """
  def get_recently_updated_media_by_ids(ids_and_times, opts \\ []) do
    ids = Enum.map(ids_and_times, &elem(&1, 0))

    media =
      from(m in Media, where: m.id in ^ids)
      |> query_media(Keyword.take(opts, [:for_user, :include_deleted, :preload_updates]))
      |> Map.new(&{&1.id, &1})

    for {id, last_update_time} <- ids_and_times, item = media[id] do
      %{item | last_update_time: last_update_time}
      |> restrict_updates_to_user(Keyword.get(opts, :restrict_to_user))
      |> link_updates_to_media()
    end
  end

  defp restrict_updates_to_user(%Media{updates: updates} = media, %User{id: user_id})
       when is_list(updates),
       do: %{media | updates: Enum.filter(updates, &(&1.user_id == user_id))}

  defp restrict_updates_to_user(%Media{} = media, _user), do: media

  @doc """
  Returns the list of media subscribed to by the given user.
  """
  def list_subscribed_media(%User{} = user) do
    user
    |> Ecto.assoc(:subscribed_media)
    |> order_by(desc: :inserted_at)
    |> hydrate_media_query()
    |> Repo.all()
    |> link_updates_to_media()
  end

  defp preload_media_versions(query) do
    query |> preload(versions: [artifacts: [:uploading_token]])
  end

  defp preload_media_updates(query) do
    # TODO: should this be pulled into the Updates context somehow?
    # Note: we don't preload `media` on updates -- that would re-fetch the parent media (with all of
    # its attribute data) a second time. `link_updates_to_media/1` points it at the parent instead.
    query
    |> preload(
      updates: [
        :user,
        :media_version,
        :api_token
      ]
    )
  end

  # The linked media doesn't have its own updates, versions, etc. loaded. Otherwise, every update would
  # contain all of them, and as copying to another process (e.g., a `Task`) duplicates shared terms,
  # the size of the copy would grow with the square of the number of updates.
  defp link_updates_to_media(%Media{updates: updates} = media) when is_list(updates) do
    parent =
      media
      |> Ecto.reset_fields([:updates, :versions, :attr_assignments])
      |> Map.update!(:project, fn
        %Project{} = project -> Ecto.reset_fields(project, [:memberships])
        project -> project
      end)

    %{media | updates: Enum.map(updates, &%{&1 | media: parent})}
  end

  defp link_updates_to_media(%Media{} = media), do: media
  defp link_updates_to_media(nil), do: nil

  defp link_updates_to_media(results) when is_list(results),
    do: Enum.map(results, &link_updates_to_media/1)

  defp link_updates_to_media(%{entries: entries} = page),
    do: %{page | entries: link_updates_to_media(entries)}

  defp link_updates_to_media(other), do: other

  defp preload_media_project(query) do
    query |> preload(project: [memberships: [:user]])
  end

  defp preload_media_assignees(query) do
    query |> preload(attr_assignments: [:user])
  end

  defp apply_user_fields(query, user, opts)

  defp apply_user_fields(query, nil, _opts) do
    query
  end

  defp apply_user_fields(media_query, %User{} = user, opts) do
    # Subscriptions and assignments are unique per user and media, so joining them can't duplicate
    # rows. Unread notifications aren't, so we check whether one exists instead of joining them:
    # joining would require a `distinct` over every column, which forces Postgres to read and sort
    # the full contents of every matching incident before it can apply a limit.
    from(m in media_query,
      left_join: s in Platform.Material.MediaSubscription,
      as: :subscription,
      on: s.media_id == m.id and s.user_id == ^user.id,
      left_join: a in Platform.Material.MediaAssignment,
      as: :assignment,
      on: a.media_id == m.id and a.user_id == ^user.id,
      select_merge: %{
        has_unread_notification: MediaSearch.has_unread_notification(m.id, ^user.id),
        has_subscription: not is_nil(s),
        is_assigned: not is_nil(a)
      },
      where: ^(not Keyword.get(opts, :limit_to_subscriptions, false)) or not is_nil(s),
      where: ^(not Keyword.get(opts, :limit_to_assignments, false)) or not is_nil(a)
    )
    |> then(fn query ->
      if Keyword.get(opts, :limit_to_unread_notifications, false) do
        where(query, [m], MediaSearch.has_unread_notification(m.id, ^user.id))
      else
        query
      end
    end)
  end

  def maybe_filter_accessible_to_user(query, opts) do
    user = Keyword.get(opts, :for_user)

    if is_nil(user) do
      query
    else
      query =
        query
        |> then(fn q ->
          if has_named_binding?(q, :project_membership) do
            q
          else
            join(
              q,
              :left,
              [m],
              sub in Platform.Projects.ProjectMembership,
              on: sub.project_id == m.project_id and sub.user_id == ^user.id,
              as: :project_membership
            )
          end
        end)
        |> where([m, project_membership: pm], not is_nil(pm))
        |> then(fn q ->
          if Keyword.get(opts, :exclude_archived_projects, false) do
            join(
              q,
              :left,
              [m],
              project in Platform.Projects.Project,
              on: project.id == m.project_id,
              as: :project
            )
            |> where([m, project: p], p.active)
          else
            q
          end
        end)

      query
      |> where(
        [m, project_membership: pm],
        pm.role == :owner or pm.role == :manager or
          (^"Hidden" not in m.attr_restrictions or is_nil(m.attr_restrictions))
      )
    end
  end

  @doc """
  Gets a single media.

  Raises `Ecto.NoResultsError` if the Media does not exist.

  ## Examples

      iex> get_media!(123)
      %Media{}

      iex> get_media!(456)
      ** (Ecto.NoResultsError)

  """
  def get_media!(id), do: Repo.get!(Media |> hydrate_media_query(), id) |> link_updates_to_media()

  @doc """
  Gets a single media.

  Returns `nil` if the Media does not exist.

  ## Examples

      iex> get_media(123)
      %Media{}

      iex> get_media(456)
      nil
  """
  def get_media(id, opts \\ []),
    do: Repo.get(Media |> hydrate_media_query(opts), id) |> link_updates_to_media()

  @doc """
  Gets a single media with only what is needed to edit it or to check permissions: its project and
  assignments, but not its versions or updates (of which there can be hundreds).

  Raises `Ecto.NoResultsError` if the Media does not exist.

  Options:
  - lock: true to lock the row until the end of the transaction, so that concurrent edits of the same
    media wait for each other (this does not block reads, or inserts that reference the media)
  """
  def get_media_for_edit!(id, opts \\ []) do
    media =
      Media
      |> preload_media_assignees()
      |> then(fn q ->
        if Keyword.get(opts, :lock, false), do: lock(q, "FOR NO KEY UPDATE"), else: q
      end)
      |> Repo.get!(id)

    # Projects can have hundreds of attribute definitions, so we go through the project cache (which
    # permission checks use as well) instead of preloading.
    %{media | project: Projects.get_project(media.project_id)}
  end

  @doc """
  Like `query_media/2`, but only returns the IDs of the media.
  """
  def query_media_ids(query \\ Media, opts \\ []) do
    _query_media(query, Keyword.put(opts, :hydrate, false))
    |> exclude(:select)
    |> select([m], m.id)
    |> Repo.all()
  end

  @doc """
  Creates a media.

  ## Examples

      iex> create_media(%{field: value})
      {:ok, %Media{}}

      iex> create_media(%{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def create_media(attrs \\ %{}) do
    %Media{}
    |> Media.changeset(attrs)
    |> Repo.insert()
  end

  def create_media_audited(user_or_token, attrs \\ %{}, opts \\ [])
      when is_struct(user_or_token, User) or is_struct(user_or_token, APIToken) do
    changeset =
      %Media{}
      |> Media.changeset(attrs, user_or_token)

    cond do
      !changeset.valid? ->
        {:error, changeset}

      true ->
        Repo.transaction(fn ->
          changeset = change_media(%Media{}, attrs, user_or_token)

          {:ok, media} =
            changeset
            |> Repo.insert()

          if Keyword.get(opts, :post_updates, true) do
            {:ok, _} =
              Updates.change_from_media_creation(media, user_or_token)
              |> Updates.create_update_from_changeset()
          end

          if is_struct(user_or_token, User) do
            # Automatically tag new incidents created by regular users, if desirable
            user_project_membership =
              Projects.get_project_membership_by_user_and_project_id(
                user_or_token,
                media.project_id
              )

            {:ok, media} =
              with false <- Enum.member?([:owner, :manager], user_project_membership.role),
                   new_tags_json <- System.get_env("AUTOTAG_USER_INCIDENTS"),
                   false <- is_nil(new_tags_json) or String.trim(new_tags_json) == "",
                   {:ok, new_tags} <- Jason.decode(new_tags_json),
                   false <- Enum.empty?(new_tags) do
                {:ok, new_media} =
                  update_media_attribute_audited(
                    media,
                    Attribute.get_attribute(:tags),
                    Accounts.get_auto_account(),
                    %{"attr_tags" => (media.attr_tags || []) ++ new_tags}
                  )

                {:ok, new_media}
              else
                _ -> {:ok, media}
              end

            # Subscribe the creator
            {:ok, _} = subscribe_user(media, user_or_token)
          end

          # Upload media, if provided
          for url <- Ecto.Changeset.get_field(changeset, :urls_parsed) do
            {:ok, version} =
              create_media_version_audited(media, user_or_token, %{
                upload_type: :direct,
                status: :pending,
                source_url: url,
                media_id: media.id
              })

            archive_media_version(version)
          end

          # Schedule metadata generation
          schedule_media_auto_metadata_update(media)

          media
        end)
    end
  end

  def find_raw_slug(slug) do
    val = String.split(slug, "-", parts: 2) |> tl() |> Enum.join("-")

    cond do
      Repo.exists?(Media |> where([m], m.slug == ^slug)) -> slug
      Repo.exists?(Media |> where([m], m.slug == ^val)) -> val
      true -> slug
    end
  end

  def get_raw_slug(slug) do
    # If the slug has a prefix that is not ATL, we need to strip it off
    # and look up the media by the slug without the prefix

    case String.split(slug, "-", parts: 2) do
      [prefix, slug] when prefix != "ATL" -> slug |> String.upcase()
      _ -> slug |> String.upcase()
    end
  end

  @doc """
  Gets the media with the given slug, without any of its associations.
  """
  def get_media_by_slug(slug), do: Repo.get_by(Media, slug: get_raw_slug(slug))

  def get_full_media_by_slug(slug, opts \\ []) do
    Media
    |> hydrate_media_query(opts)
    |> Repo.get_by(slug: get_raw_slug(slug))
    |> link_updates_to_media()
  end

  @doc """
  Updates a media.

  ## Examples

      iex> update_media(media, %{field: new_value})
      {:ok, %Media{}}

      iex> update_media(media, %{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def update_media(%Media{} = media, attrs) do
    media
    |> Media.changeset(attrs)
    |> Repo.update()
  end

  @doc """
  A changeset meant to be paired with bulk uploads.
  """
  def bulk_import_change(media \\ %Media{}, attrs, %Project{} = project) do
    Media.import_changeset(media, attrs, project)
  end

  @doc """
  Create the given media from the given attributes, which are assumed to be from
  import data. The Atlos bot account will also leave a comment that links to the
  provided source media URLs.
  """
  def bulk_import_create(media \\ %Media{}, attrs, %Project{} = project) do
    Repo.transaction(fn ->
      bot_account = Accounts.get_auto_account()

      changeset = Media.import_changeset(media, attrs, project)

      {:ok, media} =
        changeset
        |> Repo.insert()

      {:ok, _} =
        Updates.change_from_media_creation(media, bot_account)
        |> Updates.create_update_from_changeset()

      sources =
        attrs
        |> Map.to_list()
        |> Enum.filter(fn {k, v} ->
          # Only include strings that aren't empty
          String.starts_with?(k, "source_") && is_bitstring(v) &&
            String.length(v |> String.trim()) > 0
        end)
        |> Enum.map(fn {_k, v} -> v end)

      {:ok, _} =
        Updates.post_bot_comment(
          media,
          "This incident was created via **bulk import**, so some attributes are pre-filled." <>
            if(length(sources) > 0,
              do:
                "\n\nSource media for this incident is available at the following URLs, which Atlos will attempt to automatically archive:\n\n" <>
                  Enum.join(sources |> Enum.map(&("- " <> &1)), "\n"),
              else: ""
            )
        )

      # Attempt to archive all media versions
      for source <- sources do
        {:ok, version} =
          create_media_version(media, %{
            upload_type: :direct,
            status: :pending,
            source_url: source,
            media_id: media.id
          })

        archive_media_version(version, priority: 3, hide_version_on_failure: false)
      end

      media
    end)
  end

  @doc """
  Deletes a media.

  ## Examples

      iex> delete_media(media)
      {:ok, %Media{}}

      iex> delete_media(media)
      {:error, %Ecto.Changeset{}}

  """
  def delete_media(%Media{} = media) do
    Repo.delete(media)
  end

  @doc """
  Soft deletes a media.
  """
  def soft_delete_media_audited(%Media{} = media, %User{} = user) do
    cs = change_media(media, %{deleted: true})

    if Permissions.can_delete_media?(user, media) do
      Repo.transaction(fn ->
        update_changeset = Updates.change_from_media_deletion(media, user)
        {:ok, _} = Updates.create_update_from_changeset(update_changeset)
        {:ok, media} = Repo.update(cs)

        media
      end)
    else
      {:error,
       cs
       |> Ecto.Changeset.add_error(:deleted, "You cannot mark an incident as deleted.")}
    end
  end

  @doc """
  Soft deletes a media.
  """
  def soft_undelete_media_audited(%Media{} = media, %User{} = user) do
    cs = change_media(media, %{deleted: false})

    if Permissions.can_delete_media?(user, media) do
      Repo.transaction(fn ->
        {:ok, media} = Repo.update(cs)
        update_changeset = Updates.change_from_media_undeletion(media, user)
        {:ok, _} = Updates.create_update_from_changeset(update_changeset)

        media
      end)
    else
      {:error,
       cs
       |> Ecto.Changeset.add_error(:deleted, "You cannot undelete an incident.")}
    end
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for tracking media changes.

  ## Examples

      iex> change_media(media)
      %Ecto.Changeset{data: %Media{}}

  """
  def change_media(%Media{} = media, attrs \\ %{}, user_or_token \\ nil) do
    Media.changeset(media, attrs, user_or_token)
  end

  @doc """
  Returns the list of media_versions. Will preload the associated media.

  ## Examples

      iex> list_media_versions()
      [%MediaVersion{}, ...]

  """
  def list_media_versions do
    Repo.all(MediaVersion |> preload(:media))
  end

  @doc """
  Query the list of media versions, paginated. Will preload the associated media, unless the
  `:preload_media` option is false.
  """
  def query_media_versions_paginated(query \\ MediaVersion, opts \\ []) do
    applied_options = Keyword.merge([limit: 50], opts)

    query
    |> then(fn q ->
      if Keyword.get(opts, :preload_media, true), do: preload(q, :media), else: q
    end)
    # Fallback for null/equal values
    |> order_by(desc: :id)
    |> Repo.paginate(applied_options)
  end

  @doc """
  Gets a single media_version.

  Raises `Ecto.NoResultsError` if the Media version does not exist.

  ## Examples

      iex> get_media_version!(123)
      %MediaVersion{}

      iex> get_media_version!(456)
      ** (Ecto.NoResultsError)

  """
  def get_media_version!(id), do: Repo.get!(MediaVersion |> preload(:media), id)

  def get_media_version(id), do: Repo.get(MediaVersion |> preload(:media), id)

  def pubsub_topic_for_media(id) do
    "media_updates:#{id}"
  end

  @doc """
  Broadcast that the media was updated on its PubSub channel.
  """
  def broadcast_media_updated(media_id) do
    Task.start(fn ->
      # Add a delay to let everything settle. There's probably a way to do this more robustly.
      :timer.sleep(500)
      PubSub.broadcast(Platform.PubSub, pubsub_topic_for_media(media_id), {:media_updated})
    end)
  end

  @doc """
  Returns the largest number of visible media versions that any of the given media has.
  """
  def max_visible_media_versions(media_ids) do
    counts =
      from(v in MediaVersion,
        where: v.media_id in ^media_ids and v.visibility == :visible,
        group_by: v.media_id,
        select: %{count: count()}
      )

    Repo.one(from(c in subquery(counts), select: max(c.count))) || 0
  end

  @doc """
  Returns how many versions and files (artifacts) the given media have, and the files' total size in bytes.
  """
  def count_artifacts(media_ids) do
    Repo.one(
      from(v in MediaVersion,
        left_lateral_join:
          a in fragment(
            "SELECT true AS present, (value->>'file_size')::bigint AS size FROM jsonb_array_elements(?)",
            v.artifacts
          ),
        on: true,
        where: v.media_id in ^media_ids,
        select: %{
          versions: count(v.id, :distinct),
          files: count(a.present),
          unknown_sizes: filter(count(a.present), is_nil(a.size)),
          bytes: type(coalesce(sum(a.size), 0), :integer)
        }
      )
    )
  end

  @doc """
  Returns the number of media versions associated with the given media ID. We don't require
  the media itself, since sometimes we don't have it loaded.
  """
  def count_media_versions_for_media_id(media_id) do
    Repo.one(
      from(v in MediaVersion,
        where: v.media_id == ^media_id,
        select: count("*")
      )
    )
  end

  def get_media_versions_by_source_url(url, opts \\ []) do
    user = Keyword.get(opts, :for_user, nil)

    Repo.all(
      from(v in MediaVersion,
        where: v.source_url == ^url,
        preload: [
          media: [
            [updates: [:user, :api_token]],
            [attr_assignments: [:user]],
            :versions,
            :project
          ]
        ]
      )
      |> then(fn query ->
        if is_nil(user) do
          query
        else
          query
          |> join(:inner, [v], m in assoc(v, :media))
          |> join(:inner, [v, m], p in assoc(m, :project))
          |> join(:inner, [v, m, p], membership in assoc(p, :memberships))
          |> where([v, m, p, membersip], membersip.user_id == ^user.id)
          # If the media version is removed, make sure the member is a manager or an owner
          |> where(
            [v, m, p, membership],
            v.visibility != :removed or
              (membership.role == :owner or membership.role == :manager)
          )
        end
      end)
    )
    |> Enum.sort_by(& &1.media.id)
    |> Enum.dedup_by(& &1.media.id)
  end

  def get_media_versions_by_media(%Media{} = media) do
    Repo.all(
      from(v in MediaVersion,
        where: v.media_id == ^media.id
      )
    )
  end

  def get_media_by_source_url(source_url, opts \\ []) do
    get_media_versions_by_source_url(source_url, opts)
    |> Enum.map(& &1.media)
    |> Enum.sort()
    |> Enum.dedup()
  end

  def get_pending_media_versions() do
    Repo.all(
      from(v in MediaVersion,
        where: v.status == :pending
      )
    )
  end

  @doc """
  Gets the IDs of all media whose auto metadata was never generated, or predates `source_urls`.
  """
  def get_media_ids_without_auto_metadata_source_urls() do
    Repo.all(
      from(m in Media,
        where: is_nil(m.auto_metadata) or not fragment("? \\? ?", m.auto_metadata, "source_urls"),
        select: m.id
      )
    )
  end

  @doc """
  Updates the auto metadata for the given media. Auto metadata is a JSONB object
  that is automatically generated to help index and organize media. (E.g., it contains
  geocoding information used for search.)

  This is an internal action and does not use a changeset. It does not update the `updated_at`
  field on the given media.
  """
  def update_media_auto_metadata(%Media{} = media, metadata) do
    Repo.update_all(from(m in Media, where: m.id == ^media.id), set: [auto_metadata: metadata])
  end

  def create_media_version(%Media{} = media, attrs \\ %{}) do
    result =
      %MediaVersion{}
      |> MediaVersion.changeset(
        attrs
        |> Map.put("media_id", media.id)
        |> Map.put("scoped_id", count_media_versions_for_media_id(media.id) + 1)
        |> Utils.make_keys_strings()
      )
      |> Repo.insert()

    result
  end

  def create_media_version_audited(
        %Media{} = media,
        user_or_token,
        attrs \\ %{},
        opts \\ []
      ) do
    if Permissions.can_edit_media?(user_or_token, media) do
      Repo.transaction(fn ->
        with {:ok, version} <- create_media_version(media, attrs),
             update_changeset <-
               Updates.change_from_media_version_upload(media, user_or_token, version, attrs),
             {:ok, _} <-
               if(
                 Keyword.get(opts, :post_updates, true),
                 do: Updates.create_update_from_changeset(update_changeset),
                 else: {:ok, 0}
               ) do
          case user_or_token do
            %User{} ->
              Updates.subscribe_if_first_interaction(media, user_or_token)

            _ ->
              nil
          end

          schedule_media_auto_metadata_update(media)
          version
        else
          _ -> {:error, change_media_version(%MediaVersion{}, attrs)}
        end
      end)
    else
      # Note: Updates.create_update_from_changeset will also catch the permissions error, but it's good to have multiple layers.
      {:error,
       change_media_version(%MediaVersion{}, attrs)
       |> Ecto.Changeset.add_error(:source_url, "This media has been locked.")}
    end
  end

  def change_media_project(%Media{} = media, attrs \\ %{}, user \\ nil) do
    Media.project_changeset(media, attrs, user)
  end

  def update_media_project(%Media{} = media, attrs \\ %{}, user \\ nil) do
    change_media_project(media, attrs, user)
    |> Repo.update()
  end

  @doc """
  Duplicate (and re-process) the given media version to the new media.
  """
  def copy_media_version_to_new_media_audited(
        %MediaVersion{} = media_version,
        %Media{} = destination,
        %User{} = user,
        opts
      ) do
    {:ok, new_version} =
      create_media_version_audited(
        destination,
        user,
        Map.from_struct(
          media_version
          |> Map.put(:artifacts, Enum.map(media_version.artifacts || [], &Map.from_struct/1))
        ),
        post_updates: Keyword.get(opts, :post_updates, true)
      )

    {:ok, new_version}
  end

  @doc """
  Merges the source media versions into the destination media. If a media version's URL is already present on a media version
  in the destination, it will not be copied.
  """
  def merge_media_versions_audited(
        %Media{} = source,
        %Media{} = destination,
        %User{} = user,
        opts \\ []
      ) do
    Repo.transaction(fn ->
      destination_urls = get_media_versions_by_media(destination) |> Enum.map(& &1.source_url)

      for version <-
            get_media_versions_by_media(source) |> Enum.filter(&(&1.visibility == :visible)) do
        if is_nil(version.source_url) or not Enum.member?(destination_urls, version.source_url) do
          {:ok, _} =
            copy_media_version_to_new_media_audited(version, destination, user,
              post_updates: Keyword.get(opts, :post_updates, true)
            )
        end
      end

      if Keyword.get(opts, :post_updates, true) do
        Updates.post_bot_comment(
          source,
          "[[@#{user.username}]] merged this incident's media into [[#{Media.slug_to_display(destination)}]]."
        )

        Updates.post_bot_comment(
          destination,
          "[[@#{user.username}]] merged [[#{Media.slug_to_display(source)}]]'s media into this incident."
        )
      end
    end)
  end

  @doc """
  Copies the given media into the given project.
  """
  def copy_media_to_project_audited(
        %Media{} = source,
        %Projects.Project{} = destination,
        %User{} = user,
        opts \\ []
      ) do
    Repo.transaction(fn ->
      {:ok, new_media} =
        create_media_audited(
          user,
          Map.from_struct(%{
            source
            | project_id: destination.id,
              id: nil,
              slug: nil,
              auto_metadata: nil,
              project_attributes: nil
          }),
          post_updates: Keyword.get(opts, :post_updates, true)
        )

      # Preload all the information we need to copy over; the changeset will
      # break if we don't preload all the associations, even though there aren't
      # any at this point.
      new_media = get_media_for_edit!(new_media.id)

      # Rip through all the old attributes, and try to copy them to the new media
      new_proj_attributes = Attribute.active_attributes(project: destination)

      Enum.each(Attribute.set_for_media(source, project: source.project), fn attr ->
        equivalent_attr =
          Enum.find(
            new_proj_attributes,
            &(Attribute.standardized_label(&1, project: destination) ==
                Attribute.standardized_label(attr, project: source.project))
          )

        # Try to set the attribute; no worries if it fails (they might not have permission to edit it, or it may be an invalid option)
        if equivalent_attr do
          update_media_attribute_audited(
            new_media,
            equivalent_attr,
            user,
            cond do
              equivalent_attr.schema_field == :project_attributes ->
                %{
                  "project_attributes" => %{
                    equivalent_attr.name => %{
                      "id" => equivalent_attr.name,
                      "value" => get_attribute_value(source, attr)
                    }
                  }
                }

              equivalent_attr.schema_field == :attr_geolocation ->
                {lng, lat} = get_attribute_value(source, attr).coordinates
                %{"location" => "#{lat}, #{lng}"}

              equivalent_attr.type == :multi_users ->
                %{
                  to_string(equivalent_attr.schema_field) =>
                    get_attribute_value(source, attr) |> Enum.map(& &1.user_id)
                }

              true ->
                %{to_string(equivalent_attr.schema_field) => get_attribute_value(source, attr)}
            end,
            post_updates: Keyword.get(opts, :post_updates, true)
          )
        end
      end)

      {:ok, _} = merge_media_versions_audited(source, new_media, user, post_updates: false)

      if Keyword.get(opts, :post_updates, true) do
        Updates.post_bot_comment(
          source,
          "[[@#{user.username}]] copied this incident to create [[#{Media.slug_to_display(new_media |> Map.put(:project, destination))}]]."
        )

        Updates.post_bot_comment(
          new_media,
          "[[@#{user.username}]] created this incident by copying [[#{Media.slug_to_display(source)}]]."
        )
      end

      new_media
    end)
  end

  @doc """
  Updates a media_version.

  ## Examples

      iex> update_media_version(media_version, %{field: new_value})
      {:ok, %MediaVersion{}}

      iex> update_media_version(media_version, %{field: bad_value})
      {:error, %Ecto.Changeset{}}

  """
  def update_media_version(%MediaVersion{} = media_version, attrs) do
    res =
      media_version
      |> MediaVersion.changeset(attrs)
      |> Repo.update()

    schedule_media_auto_metadata_update(media_version.media_id)

    res
  end

  @doc """
  Adds an artifact to a media version.
  """
  def add_artifact_to_media_version(
        %MediaVersion{} = media_version,
        %MediaVersion.MediaVersionArtifact{} = artifact
      ) do
    res =
      media_version
      |> MediaVersion.changeset(%{})
      |> Ecto.Changeset.put_embed(:artifacts, media_version.artifacts ++ [artifact])
      |> Repo.update()

    schedule_media_auto_metadata_update(media_version.media_id)

    res
  end

  @doc """
  Schedules a given media version for rearchival.
  """
  def rearchive_media_version(%MediaVersion{} = media_version) do
    if System.get_env("MIX_ENV") != "test" do
      Auditor.log(
        :media_version_rearchive,
        %{
          "media_version_id" => media_version.id
        }
      )

      if media_version.status == :error do
        # Change status to pending
        {:ok, _} = update_media_version(media_version, %{status: :pending})
      end

      Platform.Workers.Archiver.new(%{"media_version_id" => media_version.id, "rearchive" => true})
      |> Oban.insert!()
    end
  end

  @doc """
  Deletes a media_version.

  ## Examples

      iex> delete_media_version(media_version)
      {:ok, %MediaVersion{}}

      iex> delete_media_version(media_version)
      {:error, %Ecto.Changeset{}}

  """
  def delete_media_version(%MediaVersion{} = media_version) do
    Repo.delete(media_version)
  end

  @doc """
  Returns an `%Ecto.Changeset{}` for tracking media_version changes.

  ## Examples

      iex> change_media_version(media_version)
      %Ecto.Changeset{data: %MediaVersion{}}

  """
  def change_media_version(%MediaVersion{} = media_version, attrs \\ %{}) do
    MediaVersion.changeset(media_version, attrs)
  end

  @doc """
  Performs an archive of the given media version. Status must be pending. No-op
  when running in a test.

  Options:
  - priority: 0-3, the priority (default 1)
  - hide_version_on_failure: true/false, whether to hide versions that failed
  """
  def archive_media_version(
        %MediaVersion{status: :pending, id: id} = _version,
        opts \\ []
      ) do
    if System.get_env("MIX_ENV") != "test" do
      %{
        "media_version_id" => id,
        "hide_version_on_failure" => Keyword.get(opts, :hide_version_on_failure, false),
        "clone_from_media_version_id" => Keyword.get(opts, :clone_from, nil)
      }
      |> Platform.Workers.Archiver.new(priority: Keyword.get(opts, :priority, 1))
      |> Oban.insert!()
    end
  end

  @doc """
  Schedules the given media to have its auto-metadata updated.

  Options:
  - priority: 0-3, the priority (default 1)
  """
  def schedule_media_auto_metadata_update(id, opts \\ [])

  def schedule_media_auto_metadata_update(%Media{id: id} = _media, opts) do
    schedule_media_auto_metadata_update(id, opts)
  end

  def schedule_media_auto_metadata_update(id, opts) do
    Logger.info("Scheduling auto-metadata update for media #{id}")

    %{
      "media_id" => id
    }
    |> Platform.Workers.AutoMetadata.new(priority: Keyword.get(opts, :priority, 1))
    |> Oban.insert!()
  end

  @doc """
  Get a signed URL for the media version. Type can be :original or :thumb (defaults to :original).
  """
  def media_version_location(version, media, type \\ :original) do
    cond do
      is_nil(version.file_location) ->
        nil

      String.starts_with?(version.file_location, "https://") ->
        version.file_location

      true ->
        Uploads.WatermarkedMediaVersion.url({version.file_location, media}, type,
          signed: true,
          expires_in: 60 * 60 * 6
        )
    end
  end

  @doc """
  Get a signed URL for the media version artifact.
  """
  defmemo media_version_artifact_location(artifact, opts \\ []), expires_in: 60 * 1000 do
    cond do
      is_nil(artifact.file_location) ->
        nil

      String.starts_with?(artifact.file_location, "https://") ->
        artifact.file_location

      true ->
        Uploads.MediaVersionArtifact.url(
          {artifact.file_location, artifact},
          Keyword.get(opts, :version, :original),
          signed: true,
          expires_in: 60 * 60 * 6
        )
    end
  end

  @doc """
  Changeset for multiple media attributes at a time. Delegates most functionality to change_media_attribute, so it also checks permissions.
  """
  def change_media_attributes(
        %Media{} = media,
        attributes,
        attrs,
        opts \\ []
      ) do
    Attribute.combined_changeset(media, attributes, attrs, opts)
  end

  @doc """
  Changeset for the media attribute. Also checks permissions.
  """
  def change_media_attribute(
        %Media{} = media,
        %Attribute{} = attribute,
        attrs \\ %{},
        opts \\ []
      ) do
    Attribute.combined_changeset(
      media,
      attribute,
      attrs,
      opts
    )
  end

  def update_media_attribute(media, %Attribute{} = attribute, attrs, opts \\ []) do
    # Update the media in case it was recently updated elsewhere
    media = get_media!(media.id)

    result =
      media
      |> Attribute.combined_changeset([attribute], attrs, opts)
      |> Repo.update()

    invalidate_attribute_values_cache()

    result
  end

  @doc """
  Set the value of the given attribute on the given media. Works for both core and project attributes. Does not check permissions. Meant for internal use (e.g., in migrations) when you don't want to fiddle with putting together a correct set of attributes for the embedded cast.
  """
  def update_media_attribute_internal(media, %Attribute{} = attribute, value) do
    case attribute.schema_field do
      :project_attributes ->
        update_media_attribute(
          media,
          attribute,
          %{
            "project_attributes" => %{
              "0" => %{"id" => attribute.name, "value" => value, "project_id" => media.project_id}
            }
          },
          allow_invalid_selects: true,
          verify_change_exists: false
        )

      _ ->
        update_media_attribute(media, attribute, %{attribute.schema_field => value},
          allow_invalid_selects: true,
          verify_change_exists: false
        )
    end
  end

  def update_media_attributes(media, attributes, attrs, opts \\ []) do
    change_media_attributes(media, attributes, attrs, opts)
    |> update_media_attributes_from_changeset(attributes)
  end

  defp update_media_attributes_from_changeset(changeset, attributes) do
    result = Repo.update(changeset)

    # The cache only holds the values of multi-selects, and is expensive to rebuild
    if Enum.any?(attributes, &(&1.type == :multi_select)) do
      invalidate_attribute_values_cache()
    end

    result
  end

  def get_attribute_value(%Media{} = media, %Attribute{} = attr, opts \\ []) do
    value =
      case attr.schema_field do
        :project_attributes ->
          media
          |> Map.get(:project_attributes, [])
          |> Enum.find(fn pa -> pa.id == attr.name end)
          |> case do
            nil -> nil
            %Platform.Material.Media.ProjectAttributeValue{value: value} -> value
          end

        v ->
          media
          |> Map.get(v)
      end

    # If the type is a multi select and the value is not a list, return a list.
    # This is necessary when you change an attribute from type single select to
    # type multiple select and there is already data.
    value =
      if attr.type == :multi_select && !is_list(value) && not is_nil(value) do
        [value]
      else
        value
      end

    if Keyword.get(opts, :format_dates, false) do
      case attr.type do
        :date ->
          value
          |> Platform.Utils.format_date()

        _ ->
          value
      end
    else
      value
    end
  end

  @doc """
  Do an audited update of the given attribute. Will broadcast change via PubSub.
  """
  def update_media_attribute_audited(
        media,
        %Attribute{} = attribute,
        %User{} = user,
        attrs,
        opts \\ []
      ) do
    update_media_attributes_audited(media, [attribute], attrs, opts |> Keyword.put(:user, user))
  end

  @doc """
  Do an audited update of the given attributes. Will broadcast change via PubSub.

  Either `user` or `api_token` must be provided in opts.
  """
  def update_media_attributes_audited(media, attributes, attrs, opts \\ []) do
    # Get the most recent version of the media
    media = get_media_for_edit!(media.id)

    # Verify that either a user or an API token is provided
    user = Keyword.get(opts, :user, nil)
    api_token = Keyword.get(opts, :api_token, nil)

    media_changeset = change_media_attributes(media, attributes, attrs, opts)

    update_changeset =
      Updates.change_from_attributes_changeset(
        media,
        attributes,
        if(is_nil(user), do: api_token, else: user),
        media_changeset,
        attrs
      )

    # Make sure both changesets are valid. This is not critical to integrity,
    # so it is not a transaction.
    cond do
      !(media_changeset.valid? && update_changeset.valid?) ->
        {:error, media_changeset}

      true ->
        res =
          Repo.transaction(fn ->
            # In the transaction, we need to make sure we don't have any stale data
            # in the media_changeset, so we reload the media and recompute the changeset. We also lock
            # it: all project attributes are written together, so if someone else edited a different
            # attribute between our read and our write, we would undo their change.
            media = get_media_for_edit!(media.id, lock: true)

            media_changeset =
              change_media_attributes(media, attributes, attrs, user: user, api_token: api_token)

            update_changeset =
              Updates.change_from_attributes_changeset(
                media,
                attributes,
                if(is_nil(user), do: api_token, else: user),
                media_changeset,
                attrs
              )

            # Must be checked before we post the update
            is_first_interaction = !is_nil(user) && !Updates.has_interacted?(media, user)

            if Keyword.get(opts, :post_updates, true) do
              {:ok, _} = Updates.create_update_from_changeset(update_changeset)
            end

            {:ok, res} = update_media_attributes_from_changeset(media_changeset, attributes)

            if is_first_interaction do
              subscribe_user(media, user)
            end

            res
          end)

        # Schedule the media to have its auto-metadata regenerated
        schedule_media_auto_metadata_update(media)

        res
    end
  end

  @doc """
  Adds a tag to the media, if it doesn't have it yet. The media is locked while we do, so that tags that
  are added at the same time aren't lost.
  """
  def add_tag_audited(%Media{} = media, tag, %User{} = user) do
    Repo.transaction(fn ->
      media = get_media_for_edit!(media.id, lock: true)
      tags = media.attr_tags || []

      result =
        if tag in tags do
          {:ok, media}
        else
          update_media_attribute_audited(media, Attribute.get_attribute(:tags), user, %{
            "attr_tags" => tags ++ [tag]
          })
        end

      case result do
        {:ok, media} -> media
        {:error, changeset} -> Repo.rollback(changeset)
      end
    end)
  end

  @doc """
  Returns whether the update change attribute is combined or legacy. Prior to September 2022, update
  change values (e.g., `new` or `old`) were JSON encodings of the schema field value; now, update values
  are a dictionary of schema fields and their values. This allows us to encode changes to fields in the same
  update.
  """
  def is_combined_update_value(value) do
    with true <- is_map(value),
         true <- Map.get(value, "_combined", false) do
      true
    else
      _ -> false
    end
  end

  def get_subscription(%Media{} = media, %User{} = user) do
    Repo.get_by(MediaSubscription, media_id: media.id, user_id: user.id)
  end

  def subscribe_user(%Media{} = media, %User{} = user) do
    MediaSubscription.changeset(%MediaSubscription{}, %{media_id: media.id, user_id: user.id})
    |> Repo.insert(on_conflict: :nothing)
  end

  def unsubscribe_user(%Media{} = media, %User{} = user) do
    case from(s in MediaSubscription,
           where: s.media_id == ^media.id,
           where: s.user_id == ^user.id
         )
         |> Repo.delete_all() do
      {1, _} -> :ok
      _ -> :error
    end
  end

  @doc """
  Gets the IDs of the users who are subscribed to the media, and are members of its project.
  """
  def get_subscriber_ids(media_id) do
    Repo.all(
      from(w in MediaSubscription,
        where: w.media_id == ^media_id,
        inner_join: m in assoc(w, :media),
        inner_join: membership in Platform.Projects.ProjectMembership,
        on: membership.project_id == m.project_id and membership.user_id == w.user_id,
        distinct: true,
        select: w.user_id
      )
    )
  end

  def total_subscribed!(%Media{} = media) do
    [count] =
      Repo.all(
        from(w in MediaSubscription,
          where: w.media_id == ^media.id,
          select: count()
        )
      )

    count
  end

  @doc """
  Loads the user's subscriptions to the given media, as a map from media ID to subscription.
  """
  def get_subscriptions(media_ids, %User{} = user) do
    from(s in MediaSubscription, where: s.media_id in ^media_ids and s.user_id == ^user.id)
    |> Repo.all()
    |> Map.new(&{&1.media_id, &1})
  end

  @doc """
  Counts the subscribers of the given media, as a map from media ID to count. Media without
  subscribers are omitted.
  """
  def count_subscriptions(media_ids) do
    from(s in MediaSubscription,
      where: s.media_id in ^media_ids,
      group_by: s.media_id,
      select: {s.media_id, count()}
    )
    |> Repo.all()
    |> Map.new()
  end

  def total_media_in_project!(%Projects.Project{} = project) do
    [count] =
      Repo.all(
        from(m in Media,
          where: m.project_id == ^project.id,
          select: count()
        )
      )

    count
  end

  def media_thumbnail(%Media{} = media) do
    case Enum.find(
           media.versions
           |> Enum.sort_by(& &1.inserted_at, {:desc, NaiveDateTime})
           |> Enum.reverse(),
           &(!(&1.visibility != :visible or
                 Enum.empty?(Enum.filter(&1.artifacts, fn x -> x.type == :media end))))
         ) do
      nil ->
        nil

      val ->
        # Find an appropriate artifact
        artifact =
          Enum.find(
            val.artifacts,
            &(&1.type == :media)
          )

        if artifact do
          media_version_artifact_location(artifact, version: :thumbnail)
        else
          nil
        end
    end
  end

  def contributors(%Media{} = media) do
    Enum.uniq(
      media.updates
      |> Enum.filter(&(not &1.hidden))
      |> Enum.map(& &1.user)
      |> Enum.reject(&is_nil/1)
    )
  end

  @doc """
  Get the unique values of the given attribute across *all* media. Will hit the database.
  """
  def get_values_of_attribute(%Attribute{type: :multi_select} = attribute, opts \\ []) do
    project_ids = Keyword.get(opts, :project_ids)

    Media
    |> then(fn query ->
      if project_ids do
        from(m in query, where: m.project_id in ^project_ids)
      else
        query
      end
    end)
    |> select([m], fragment("unnest(?)", field(m, ^attribute.schema_field)))
    |> distinct(true)
    |> Repo.all()
  end

  @doc """
  Get the unique values of the given attribute across *all* media. May hit the database, but cached for 5 minutes.
  """
  def get_values_of_attribute_cached(%Attribute{type: :multi_select} = attribute, opts \\ []) do
    project_ids =
      case Keyword.get(opts, :projects) do
        nil -> nil
        projects -> projects |> Enum.map(& &1.id) |> Enum.sort()
      end

    _get_values_of_attribute_cached(attribute, project_ids)
  end

  # Keyed on project IDs, rather than on projects with all of their attributes and members.
  defmemo _get_values_of_attribute_cached(attribute, project_ids), expires_in: 300 * 1000 do
    get_values_of_attribute(attribute, project_ids: project_ids)
  end

  @doc """
  Invalidate the value cache for the given attribute.
  """
  def invalidate_attribute_values_cache() do
    Memoize.invalidate(__MODULE__, :_get_values_of_attribute_cached)
  end

  @doc """
  Submit the given `MediaVersion` for archival by the Internet Archive, if keys are available.
  """
  def submit_for_external_archival(%MediaVersion{source_url: nil} = _version), do: :ok
  def submit_for_external_archival(%MediaVersion{source_url: ""} = _version), do: :ok

  def submit_for_external_archival(%MediaVersion{source_url: url} = version) do
    media = Platform.Material.get_media!(version.media_id)
    project = Platform.Projects.get_project!(media.project_id)

    if project.should_sync_with_internet_archive do
      Task.start(fn ->
        key = System.get_env("SPN_ARCHIVE_API_KEY")

        if is_nil(key) do
          Logger.info(
            "Not submitting #{url} for archival by the Internet Archive; no SPN archive key available."
          )
        else
          case :hackney.post(
                 "https://web.archive.org/save",
                 [{"Authorization", "LOW #{key}"}, {"Accept", "application/json"}],
                 "url=#{url |> URI.encode_www_form()}",
                 [:with_body]
               ) do
            {:ok, 200, _, _} ->
              Logger.info("Submitted #{url} for archival by the Internet Archive.")

            error ->
              Logger.error("Unable to submit #{url} to the Internet Archive: " <> inspect(error))
          end
        end
      end)
    end
  end

  @doc """
  Get the human-readable name of the media version (e.g., ABCDEF/1). The media must match the version.
  """
  def get_human_readable_media_version_name(%Media{} = media, %MediaVersion{} = version) do
    "#{Media.slug_to_display(media)}/#{version.scoped_id}"
  end

  @doc """
  Get the categorization group for the media. Currently, this is just its status.
  """
  def get_media_organization_type(%Media{} = media) do
    media.attr_status
  end

  @doc """
  Return summary statistics about the number of incidents by status.

  Options:
  - `project_id`: filter to a particular project.
  - `for_user`: filter to incidents accessible to the given user
  - `exclude_archived_projects`: exclude projects that are archived
  """
  defmemo status_overview_statistics(opts \\ []), expires_in: 1000 do
    from(m in Media,
      where: not m.deleted,
      group_by: m.attr_status,
      select: {m.attr_status, count(m.id)}
    )
    |> maybe_filter_accessible_to_user(opts)
    |> then(fn query ->
      case Keyword.get(opts, :project_id) do
        nil ->
          query

        project_id ->
          from(m in query, where: m.project_id == ^project_id)
      end
    end)
    |> Repo.all()
  end

  def get_media_version_tags(%MediaVersion{} = version) do
    tags = []

    tags =
      case version.visibility do
        :hidden -> ["Removed" | tags]
        _ -> tags
      end

    tags =
      case Map.get(version.metadata, "is_likely_authwalled") do
        true -> ["Authwall" | tags]
        _ -> tags
      end

    tags =
      case Map.get(version.metadata, "crawl_successful") do
        false -> ["Snapshot Unavailable" | tags]
        _ -> tags
      end

    tags
  end

  def get_media_version_title(%MediaVersion{} = version) do
    (Map.get(version.metadata || %{}, "page_info") || %{}) |> Map.get("title", version.source_url) ||
      "Source Material"
  end

  def clone_media(%Media{} = media, %Project{} = into_project) do
    # First we copy the media itself; we already have a mechanism to do this
    {:ok, new_media} =
      copy_media_to_project_audited(media, into_project, Accounts.get_auto_account(),
        post_updates: false
      )

    # Now we just need to copy all the updates
    for update <- media.updates do
      old_attrs = Attribute.active_attributes(project: media.project)

      # Here's a horrible hack. We need to change the IDs of attributes in the update JSON to match the IDs of the attributes in the new project.
      # So we do a string find-and-replace on the old_value, new_value, and modified_attribute fields.
      into_project_attributes = Attribute.active_attributes(project: into_project)

      update_attribute_ids = fn str ->
        case str do
          nil ->
            nil

          _ ->
            Enum.reduce(into_project_attributes, str, fn attribute, json ->
              old_attribute =
                Enum.find(
                  old_attrs,
                  &(Attribute.standardized_label(&1, project: media.project) ==
                      Attribute.standardized_label(attribute, project: into_project))
                )

              if is_nil(old_attribute) do
                json
              else
                String.replace(json, "#{old_attribute.name}", "#{attribute.name}")
              end
            end)
        end
      end

      {:ok, _} =
        Platform.Updates.create_update_from_changeset(
          Platform.Updates.Update.raw_changeset(
            %Platform.Updates.Update{},
            update
            |> Map.from_struct()
            |> Map.put(:media_id, new_media.id)
            # Re-encode the JSON fields (new_value and old_value)
            |> Map.put(:new_value, update_attribute_ids.(update.new_value))
            |> Map.put(:old_value, update_attribute_ids.(update.old_value))
            |> Map.put(:modified_attribute, update_attribute_ids.(update.modified_attribute)),
            cast_sensitive_data: true
          )
        )
    end

    {:ok, new_media}
  end

  def incidents_edited_per_user_in_last_month do
    Platform.Repo.all(
      from(user in Platform.Accounts.User,
        join: update in Platform.Updates.Update,
        on: update.user_id == user.id,
        where: update.inserted_at > ^(DateTime.utc_now() |> DateTime.add(-30, :day)),
        group_by: [user.username],
        select: {user.username, count(fragment("DISTINCT ?", update.media_id))}
      )
    )
  end

  @doc """
  Generates a map that can be passed to an Ecto changeset to update the given
  attribute to the given value. This is necessary because built-in attributes
  are expressed as keys in the root of the media, while project attributes are
  expressed as keys in the `project_attributes` map.
  """
  def generate_attribute_change_params(
        %Attribute{} = attribute,
        value,
        %Project{} = project,
        existing_map \\ %{}
      ) do
    case attribute.schema_field do
      :project_attributes ->
        existing = existing_map["project_attributes"] || %{}

        Map.put(
          existing_map,
          "project_attributes",
          Map.put(
            existing,
            to_string(map_size(existing)),
            %{
              "id" => attribute.name,
              "value" => value,
              "project_id" => project.id
            }
          )
        )

      _ ->
        Map.put(existing_map, to_string(attribute.schema_field), value)
    end
  end
end
