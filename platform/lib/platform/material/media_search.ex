defmodule Platform.Material.MediaSearch do
  use Ecto.Schema
  import Ecto.Query
  alias Ecto.UUID
  alias Platform.Material.Media
  alias Platform.Material.MediaSearchDocument

  # Up to how many incidents we compare with the search terms one by one
  @small_project_size 200

  # Search components:
  #   - Query (string)
  #   - Date
  #   - Status
  #   - Sort by
  #   - Display (used by views)
  @types %{
    query: :string,
    sort: :string,
    attr_status: {:array, :string},
    attr_tags: {:array, :string},
    attr_sensitive: {:array, :string},
    attr_date_min: :date,
    attr_date_max: :date,
    attr_geolocation: :string,
    attr_geolocation_radius: :integer,
    project_id: :string,
    no_media_versions: :boolean,
    # User id
    only_subscribed_id: :string,
    # User id
    only_assigned_id: :string,
    # User id
    has_been_edited_by_id: :string,
    only_has_unread_notifications: :boolean,
    display: :string,
    deleted: :boolean,
    page: :integer
  }

  @doc """
  Query expression for whether the user has an unread notification about the media.
  """
  defmacro has_unread_notification(media_id, user_id) do
    quote do
      fragment(
        "EXISTS (SELECT 1 FROM notifications n WHERE n.media_id = ? AND n.user_id = ? AND NOT n.read)",
        unquote(media_id),
        type(unquote(user_id), :binary_id)
      )
    end
  end

  def changeset(params \\ %{}) do
    data = %{}

    {data, @types}
    |> Ecto.Changeset.cast(params, Map.keys(@types))
    |> Ecto.Changeset.validate_change(:attr_geolocation, fn _, value ->
      case parse_location(value) do
        :error ->
          [
            attr_geolocation:
              "Invalid location. Please enter a valid latitude and longitude, separated by a comma."
          ]

        _ ->
          []
      end
    end)
    |> Ecto.Changeset.validate_length(:query, max: 256)
    |> Ecto.Changeset.validate_inclusion(:sort, [
      "uploaded_desc",
      "uploaded_asc",
      "modified_desc",
      "modified_asc",
      "description_desc",
      "description_asc",
      "date_desc",
      "date_asc"
    ])
  end

  defp parse_location(location_string) do
    coords =
      (location_string || "")
      |> String.trim()
      |> String.split(",")

    case coords do
      [""] ->
        nil

      [lat_string, lon_string] ->
        with {lat, ""} <- Float.parse(lat_string |> String.trim()),
             {lon, ""} <- Float.parse(lon_string |> String.trim()) do
          %Geo.Point{
            coordinates: {lon, lat},
            srid: 4326
          }
        else
          _ -> :error
        end

      _ ->
        :error
    end
  end

  defp apply_query_component(queryable, changeset, :query) do
    case Map.get(changeset.changes, :query) do
      nil -> queryable
      query -> Media.text_search(query, queryable, documents_to_search(changeset))
    end
  end

  defp apply_query_component(queryable, changeset, :attr_status) do
    case Map.get(changeset.changes, :attr_status) do
      nil -> queryable
      [] -> queryable
      query -> where(queryable, [m], m.attr_status in ^query)
    end
  end

  defp apply_query_component(queryable, changeset, :attr_date_min) do
    case Map.get(changeset.changes, :attr_date_min) do
      nil -> queryable
      query -> where(queryable, [m], m.attr_date >= ^query)
    end
  end

  defp apply_query_component(queryable, changeset, :attr_date_max) do
    case Map.get(changeset.changes, :attr_date_max) do
      nil -> queryable
      query -> where(queryable, [m], m.attr_date <= ^query)
    end
  end

  defp apply_query_component(queryable, changeset, :attr_tags) do
    case Map.get(changeset.changes, :attr_tags) do
      nil ->
        queryable

      [] ->
        queryable

      # Or, there must be some intersection between the two arrays
      values ->
        where(
          queryable,
          [m],
          fragment("? && ?", m.attr_tags, ^values) or
            ("[Unset]" in ^values and (is_nil(m.attr_tags) or m.attr_tags == ^[]))
        )
    end
  end

  defp apply_query_component(queryable, changeset, :attr_sensitive) do
    case Map.get(changeset.changes, :attr_sensitive) do
      nil ->
        queryable

      [] ->
        queryable

      # Or, there must be some intersection between the two arrays
      values ->
        where(
          queryable,
          [m],
          fragment("? && ?", m.attr_sensitive, ^values) or
            ("[Unset]" in ^values and (is_nil(m.attr_sensitive) or m.attr_sensitive == ^[]))
        )
    end
  end

  defp apply_query_component(queryable, changeset, :attr_geolocation) do
    case parse_location(Map.get(changeset.changes, :attr_geolocation)) do
      # Or, there must be some intersection between the two arrays
      %Geo.Point{coordinates: {lon, lat}} ->
        where(
          queryable,
          [m],
          fragment(
            "ST_DWithin(?, St_SetSRID(ST_MakePoint(?, ?), 4326), ?)",
            m.attr_geolocation,
            ^lon,
            ^lat,
            ^(Map.get(changeset.changes, :attr_geolocation_radius, 10) * (0.01 / 1.11))
          )
        )

      _ ->
        queryable
    end
  end

  defp apply_query_component(queryable, changeset, :project_id) do
    case Map.get(changeset.changes, :project_id) do
      nil -> queryable
      "unset" -> where(queryable, [m], is_nil(m.project_id))
      value -> where(queryable, [m], m.project_id == ^value)
    end
  end

  defp apply_query_component(queryable, changeset, :no_media_versions) do
    case Map.get(changeset.changes, :no_media_versions, nil) do
      nil ->
        queryable

      false ->
        where(
          queryable,
          [u],
          fragment(
            "EXISTS (SELECT * FROM media_versions other WHERE other.media_id = ? AND other.visibility = 'visible')",
            u.id
          )
        )

      true ->
        where(
          queryable,
          [u],
          fragment(
            "NOT EXISTS (SELECT * FROM media_versions other WHERE other.media_id = ? AND other.status = 'complete' AND other.visibility = 'visible')",
            u.id
          )
        )
    end
  end

  defp apply_query_component(queryable, changeset, :only_subscribed_id) do
    case UUID.cast(Map.get(changeset.changes, :only_subscribed_id, "")) do
      :error ->
        queryable

      {:ok, value} ->
        from q in queryable,
          join: s in assoc(q, :subscriptions),
          where: s.user_id == ^value
    end
  end

  defp apply_query_component(queryable, changeset, :only_assigned_id) do
    case UUID.cast(Map.get(changeset.changes, :only_assigned_id, "")) do
      :error ->
        queryable

      {:ok, value} ->
        from q in queryable,
          join: a in assoc(q, :attr_assignments),
          where: a.user_id == ^value
    end
  end

  defp apply_query_component(queryable, changeset, :has_been_edited_by_id) do
    case UUID.cast(Map.get(changeset.changes, :has_been_edited_by_id, "")) do
      :error ->
        queryable

      {:ok, value} ->
        # An editor usually has several updates per incident, so joining would duplicate results
        where(
          queryable,
          [m],
          fragment(
            "EXISTS (SELECT 1 FROM updates u WHERE u.media_id = ? AND u.user_id = ? AND u.type != 'comment')",
            m.id,
            type(^value, :binary_id)
          )
        )
    end
  end

  defp apply_query_component(queryable, changeset, :only_has_unread_notifications, current_user) do
    case Map.get(changeset.changes, :only_has_unread_notifications, false) and
           not is_nil(current_user) do
      false ->
        queryable

      true ->
        where(queryable, [m], has_unread_notification(m.id, ^current_user.id))
    end
  end

  defp apply_sort(queryable, changeset) do
    # Returns a {queryable, pagination_opts} tuple.
    uploaded_desc = {queryable |> Ecto.Query.order_by([i], desc: i.inserted_at), []}

    case Map.get(changeset.changes, :sort) do
      nil ->
        uploaded_desc

      query ->
        case query do
          "uploaded_desc" ->
            uploaded_desc

          "uploaded_asc" ->
            {queryable |> Ecto.Query.prepend_order_by([i], asc: i.inserted_at), []}

          "modified_desc" ->
            {queryable |> Ecto.Query.prepend_order_by([i], desc: i.updated_at), []}

          "modified_asc" ->
            {queryable |> Ecto.Query.prepend_order_by([i], asc: i.updated_at), []}

          "description_desc" ->
            {queryable |> Ecto.Query.prepend_order_by([i], desc: i.attr_description), []}

          "description_asc" ->
            {queryable |> Ecto.Query.prepend_order_by([i], asc: i.attr_description), []}

          "date_desc" ->
            {queryable |> Ecto.Query.prepend_order_by([i], desc: i.attr_date), []}

          "date_asc" ->
            {queryable |> Ecto.Query.prepend_order_by([i], asc: i.attr_date), []}
        end
    end
  end

  defp apply_deleted({queryable, options}, changeset) do
    # Returns a {queryable, pagination_opts} tuple.
    if Map.get(changeset.changes, :deleted, false) do
      {queryable |> Ecto.Query.where([u], u.deleted),
       Keyword.merge(options, include_deleted: true)}
    else
      {queryable |> Ecto.Query.where([u], not u.deleted),
       Keyword.merge(options, include_deleted: false)}
    end
  end

  @doc """
  Builds a composeable query given the search changeset. Returns a {queryable, pagination_opts} tuple.
  """
  def search_query(queryable \\ Media, %Ecto.Changeset{} = cs, current_user \\ nil) do
    queryable
    |> apply_query_component(cs, :query)
    |> apply_query_component(cs, :attr_status)
    |> apply_query_component(cs, :attr_tags)
    |> apply_query_component(cs, :attr_sensitive)
    |> apply_query_component(cs, :attr_date_min)
    |> apply_query_component(cs, :attr_date_max)
    |> apply_query_component(cs, :attr_geolocation)
    |> apply_query_component(cs, :no_media_versions)
    |> apply_query_component(cs, :project_id)
    |> apply_query_component(cs, :only_subscribed_id)
    |> apply_query_component(cs, :only_assigned_id)
    |> apply_query_component(cs, :has_been_edited_by_id)
    |> apply_query_component(cs, :only_has_unread_notifications, current_user)
    |> apply_sort(cs)
    |> apply_deleted(cs)
  end

  # The search indexes cover all projects. Common words can match many thousands of other projects'
  # incidents, which all have to be looked up before we can discard them. So if the project is small, it's
  # faster to only look at its own incidents. For large projects, the indexes are much faster.
  defp documents_to_search(changeset) do
    with {:ok, project_id} <- UUID.cast(Map.get(changeset.changes, :project_id)),
         ids = incident_ids(project_id, @small_project_size + 1),
         true <- length(ids) <= @small_project_size do
      where(MediaSearchDocument, [d], d.media_id in ^ids)
    else
      _ -> MediaSearchDocument
    end
  end

  defp incident_ids(project_id, limit) do
    from(m in Media, where: m.project_id == ^project_id, select: m.id, limit: ^limit)
    |> Platform.Repo.all()
  end

  @doc """
  Filters the query results so that they are viewable to the given user
  """
  def filter_viewable(queryable \\ Media, %Platform.Accounts.User{} = user) do
    queryable |> Platform.Material.maybe_filter_accessible_to_user(for_user: user)
  end
end
