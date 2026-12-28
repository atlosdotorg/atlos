defmodule Platform.Statistics do
  @moduledoc """
  Usage statistics for admins, computed from the `updates` table (the durable
  activity log) with grouped SQL queries.

  The usage page is driven by a `Platform.Statistics.Query`: `summary/1`
  returns its headline numbers and `breakdown/1` splits one of them. Both
  count the same rows, so they always agree with each other.

  Activity is counted as follows:

  - An update made by a person is that person's activity.
  - An update made with an API token has no user. It counts as activity unless
    `include_api` is false, but never as an active person.
  - Updates posted by the Atlos bot account are never counted. They are
    reactions to other activity rather than usage in their own right.

  Days are UTC days, matching how timestamps are stored.
  """

  use Memoize
  import Ecto.Query, warn: false

  alias Platform.Accounts.User
  alias Platform.Projects.Project
  alias Platform.Projects.ProjectMembership
  alias Platform.Repo
  alias Platform.Statistics.Query
  alias Platform.Updates.Update

  @bot_username "Atlos"

  # Which bucket of its own period a time falls into, counting from zero
  defmacrop bucket_index(time, start, prior_start, bucket_seconds) do
    quote do
      fragment(
        "floor(extract(epoch from ? - (case when ? >= ? then ?::timestamp else ?::timestamp end)) / ?::int)::int",
        unquote(time),
        unquote(time),
        unquote(start),
        unquote(start),
        unquote(prior_start),
        unquote(bucket_seconds)
      )
    end
  end

  @doc """
  The numbers for each metric over the query's dates and for the same length of
  time before them, honoring its filters.

  Returns a map from metric to `%{current:, prior:, buckets:, prior_buckets:}`,
  where the bucket lists hold one count per `Query.window/2` bucket. The
  `:active` totals count each person once, so they are not the sum of their
  buckets. `:signups` is only included when it is the query's metric.
  """
  def summary(%Query{} = query) do
    window = Query.window(query)
    types = activity_types(query)

    counted =
      from(f in subquery(facts(query, window)),
        select: %{
          contributions: filter(count(), f.type in ^types),
          edits: filter(count(), f.type == :update_attribute),
          uploads: filter(count(), f.type == :upload_version),
          comments: filter(count(), f.type == :comment),
          incidents: filter(count(), f.type == :create),
          active: filter(count(f.user_id, :distinct), f.type in ^types)
        }
      )

    by_bucket =
      from(f in counted,
        group_by: [f.current, f.bucket],
        select_merge: %{current: f.current, bucket: f.bucket}
      )
      |> Repo.all()

    by_period =
      from(f in counted, group_by: f.current, select_merge: %{current: f.current})
      |> Repo.all()
      |> Map.new(&{&1.current, &1})

    metrics =
      Map.new([:contributions, :edits, :uploads, :comments, :incidents, :active], fn metric ->
        {metric,
         %{
           current: get_in(by_period, [true, metric]) || 0,
           prior: get_in(by_period, [false, metric]) || 0,
           buckets: fill(by_bucket, true, metric, window),
           prior_buckets: fill(by_bucket, false, metric, window)
         }}
      end)

    if query.metric == :signups,
      do: Map.put(metrics, :signups, signups(query, window)),
      else: metrics
  end

  @doc """
  Splits the query's metric along its `split`, with one row per value that had
  any activity in either period.

  Returns a list of `%{key:, current:, prior:, buckets:}`. Keys are activity
  names, project ids, user ids, roles, `"YYYY-MM"` sign-up months, or sources.
  API activity has no person, role, or sign-up month, and is keyed `:api` in
  those splits. `:none` stands for incidents outside any project, or people
  who are not currently members of the project they contributed to.

  With the `:active` metric, someone who appears in several rows is counted in
  each of them, so the rows can add up to more than the total.
  """
  def breakdown(%Query{split: :total}), do: []
  def breakdown(%Query{metric: :signups}), do: []

  def breakdown(%Query{} = query) do
    window = Query.window(query)
    types = breakdown_types(query)

    facts =
      from(f in subquery(facts(query, window)),
        where: f.type in ^types,
        group_by: [f.key, f.api, f.current],
        select: %{key: f.key, api: f.api, current: f.current}
      )

    counted =
      if query.metric == :active do
        from(f in facts,
          where: not is_nil(f.user_id),
          select_merge: %{count: count(f.user_id, :distinct)}
        )
      else
        from(f in facts, select_merge: %{count: count()})
      end

    # People can be active in many buckets, so their totals need their own query
    by_bucket =
      from(f in counted, group_by: f.bucket, select_merge: %{bucket: f.bucket}) |> Repo.all()

    by_period = if query.metric == :active, do: Repo.all(counted), else: by_bucket

    totals = Enum.group_by(by_period, &row_key(query.split, &1))
    buckets = Enum.group_by(by_bucket, &row_key(query.split, &1))

    Enum.map(totals, fn {key, rows} ->
      %{
        key: key,
        current: sum_counts(rows, true),
        prior: sum_counts(rows, false),
        buckets: fill(buckets[key], true, :count, window)
      }
    end)
  end

  @doc """
  A quick count of the last `days` days for the activity page, as
  `%{updates:, users:, incidents:, projects:}`. Matches the feed beneath it, so
  it includes the bot's updates, though the bot is not counted as a user.
  """
  defmemo recent_activity(days), expires_in: 60_000 do
    from(u in Update,
      join: m in assoc(u, :media),
      left_join: a in assoc(u, :user),
      where: u.inserted_at >= ^days_ago(days),
      select: %{
        updates: count(u.id),
        users: filter(count(u.user_id, :distinct), a.username != @bot_username),
        incidents: count(u.media_id, :distinct),
        projects: count(m.project_id, :distinct)
      }
    )
    |> Repo.one()
  end

  @doc """
  Projects with activity in the last `days` days, most recently active first.
  """
  defmemo recently_active_projects(days), expires_in: 60_000 do
    from(p in Project,
      join: m in assoc(p, :media),
      join: u in assoc(m, :updates),
      where: u.inserted_at >= ^days_ago(days),
      group_by: p.id,
      order_by: [desc: max(u.inserted_at)]
    )
    |> Repo.all()
  end

  @doc """
  Every member of a project with their own activity in it, least recently
  active first. The dates come from the query; its filters are ignored.

  Returns a list of `%{membership:, user:, current:, prior:, lifetime:,
  last_active_at:}`.
  """
  def project_members(project_id, %Query{} = query) do
    from(pm in ProjectMembership,
      where: pm.project_id == ^project_id,
      join: user in assoc(pm, :user),
      as: :user,
      left_join: up in subquery(updates_with_project()),
      as: :update,
      on: up.user_id == pm.user_id and up.project_id == pm.project_id,
      group_by: [pm.id, user.id],
      order_by: [asc_nulls_first: max(up.inserted_at), asc: user.username],
      select: %{membership: pm, user: user}
    )
    |> select_activity(query)
    |> Repo.all()
  end

  @doc """
  Every project a person belongs to with their own activity in it, most
  recently active first. Like `project_members/2`, but with `project` in place
  of `user`.
  """
  def user_projects(user_id, %Query{} = query) do
    from(pm in ProjectMembership,
      where: pm.user_id == ^user_id,
      join: p in assoc(pm, :project),
      left_join: up in subquery(updates_with_project()),
      as: :update,
      on: up.user_id == pm.user_id and up.project_id == pm.project_id,
      group_by: [pm.id, p.id],
      order_by: [desc_nulls_last: max(up.inserted_at), asc: p.name],
      select: %{membership: pm, project: p}
    )
    |> select_activity(query)
    |> Repo.all()
  end

  @doc """
  When a person last contributed anything, anywhere, including to projects they
  have since left.
  """
  def last_contributed_at(user_id) do
    Repo.one(from(u in Update, where: u.user_id == ^user_id, select: max(u.inserted_at)))
  end

  # ---- Building blocks ----

  # One row per update in either period, with everything needed to count or group
  # it. Grouping happens outside of this subquery because Postgres does not
  # recognize a parameterized expression repeated in GROUP BY as the same one.
  defp facts(%Query{} = query, window) do
    bucket_seconds = window.bucket_days * 86_400

    from(u in Update,
      as: :update,
      join: m in assoc(u, :media),
      as: :media,
      left_join: a in assoc(u, :user),
      as: :user,
      left_join: pm in ProjectMembership,
      as: :membership,
      on: pm.user_id == u.user_id and pm.project_id == m.project_id,
      where: is_nil(a.id) or a.username != @bot_username,
      where:
        (u.inserted_at >= ^window.start and u.inserted_at < ^window.stop) or
          (u.inserted_at >= ^window.prior_start and u.inserted_at < ^window.prior_stop),
      select: %{
        type: u.type,
        user_id: u.user_id,
        current: fragment("? >= ?", u.inserted_at, ^window.start),
        bucket: bucket_index(u.inserted_at, ^window.start, ^window.prior_start, ^bucket_seconds)
      }
    )
    |> select_key(query.split)
    |> then(&if(query.include_api, do: &1, else: where(&1, [update: u], not is_nil(u.user_id))))
    |> filter_facts(query.filters)
  end

  defp select_key(query, :activity),
    do: select_merge(query, [update: u], %{key: u.type, api: false})

  defp select_key(query, :project),
    do: select_merge(query, [media: m], %{key: m.project_id, api: false})

  defp select_key(query, :person),
    do: select_merge(query, [update: u], %{key: u.user_id, api: is_nil(u.user_id)})

  defp select_key(query, :role),
    do: select_merge(query, [update: u, membership: pm], %{key: pm.role, api: is_nil(u.user_id)})

  defp select_key(query, :month) do
    select_merge(query, [update: u, user: a], %{
      key: fragment("to_char(?, 'YYYY-MM')", a.inserted_at),
      api: is_nil(u.user_id)
    })
  end

  defp select_key(query, split) when split in [:total, :source],
    do: select_merge(query, [update: u], %{key: fragment("null::text"), api: is_nil(u.user_id)})

  defp filter_facts(query, filters) do
    Enum.reduce(filters, query, fn
      {:project, ids}, query ->
        where(query, [media: m], m.project_id in ^ids)

      {:person, ids}, query ->
        where(query, [update: u], u.user_id in ^ids)

      {:role, roles}, query ->
        {none, roles} = Enum.split_with(roles, &(&1 == :none))
        outsiders = none != []

        where(
          query,
          [update: u, membership: pm],
          pm.role in ^roles or (^outsiders and is_nil(pm.id) and not is_nil(u.user_id))
        )

      {:source, sources}, query ->
        where(
          query,
          [update: u],
          (^(:people in sources) and not is_nil(u.user_id)) or
            (^(:api in sources) and is_nil(u.user_id))
        )

      {:month, months}, query ->
        where(query, [user: a], fragment("to_char(?, 'YYYY-MM')", a.inserted_at) in ^months)

      # Only applies to some metrics, so it is applied when counting
      {:activity, _}, query ->
        query
    end)
  end

  defp signups(%Query{} = query, window) do
    bucket_seconds = window.bucket_days * 86_400

    facts =
      from(a in User,
        as: :user,
        where: a.username != @bot_username,
        where:
          (a.inserted_at >= ^window.start and a.inserted_at < ^window.stop) or
            (a.inserted_at >= ^window.prior_start and a.inserted_at < ^window.prior_stop),
        select: %{
          current: fragment("? >= ?", a.inserted_at, ^window.start),
          bucket: bucket_index(a.inserted_at, ^window.start, ^window.prior_start, ^bucket_seconds)
        }
      )
      |> filter_signups(query.filters)

    rows =
      from(f in subquery(facts),
        group_by: [f.current, f.bucket],
        select: %{current: f.current, bucket: f.bucket, count: count()}
      )
      |> Repo.all()

    %{
      current: sum_counts(rows, true),
      prior: sum_counts(rows, false),
      buckets: fill(rows, true, :count, window),
      prior_buckets: fill(rows, false, :count, window)
    }
  end

  # Nobody signs up "in" a project, so project and role filters keep the people
  # who hold a matching membership now.
  defp filter_signups(query, filters) do
    memberships =
      from(pm in ProjectMembership, where: pm.user_id == parent_as(:user).id, select: 1)

    memberships =
      Enum.reduce(filters, memberships, fn
        {:project, ids}, acc -> where(acc, [pm], pm.project_id in ^ids)
        {:role, roles}, acc -> where(acc, [pm], pm.role in ^List.delete(roles, :none))
        _, acc -> acc
      end)

    query =
      if Map.has_key?(filters, :project) or Map.has_key?(filters, :role),
        do: where(query, exists(memberships)),
        else: query

    Enum.reduce(filters, query, fn
      {:person, ids}, query ->
        where(query, [user: a], a.id in ^ids)

      {:source, sources}, query ->
        where(query, ^(:people in sources))

      {:month, months}, query ->
        where(query, [user: a], fragment("to_char(?, 'YYYY-MM')", a.inserted_at) in ^months)

      _, query ->
        query
    end)
  end

  defp activity_types(%Query{filters: %{activity: activities}}),
    do: Enum.flat_map(activities, &Query.types/1)

  defp activity_types(_), do: Ecto.Enum.values(Update, :type)

  defp breakdown_types(%Query{metric: metric} = query) when metric in [:contributions, :active],
    do: activity_types(query)

  defp breakdown_types(%Query{metric: metric}), do: Query.types(metric)

  defp row_key(:activity, %{key: type}), do: Query.activity(type)
  defp row_key(:source, %{api: api}), do: if(api, do: :api, else: :people)
  defp row_key(_split, %{api: true}), do: :api
  defp row_key(_split, %{key: nil}), do: :none
  defp row_key(_split, %{key: key}), do: key

  defp sum_counts(rows, current),
    do: rows |> Enum.filter(&(&1.current == current)) |> Enum.map(& &1.count) |> Enum.sum()

  defp fill(rows, current, field, window) do
    counts =
      (rows || [])
      |> Enum.filter(&(&1.current == current))
      |> Enum.reduce(%{}, fn row, acc ->
        Map.update(acc, row.bucket, row[field], &(&1 + row[field]))
      end)

    Enum.map(0..(window.buckets - 1), &Map.get(counts, &1, 0))
  end

  defp updates_with_project do
    from(u in Update,
      join: m in assoc(u, :media),
      select: %{
        id: u.id,
        user_id: u.user_id,
        project_id: m.project_id,
        inserted_at: u.inserted_at
      }
    )
  end

  defp select_activity(queryable, %Query{} = query) do
    window = Query.window(query)

    select_merge(queryable, [update: up], %{
      lifetime: count(up.id),
      last_active_at: max(up.inserted_at),
      current:
        filter(
          count(up.id),
          up.inserted_at >= ^window.start and up.inserted_at < ^window.stop
        ),
      prior:
        filter(
          count(up.id),
          up.inserted_at >= ^window.prior_start and up.inserted_at < ^window.prior_stop
        )
    })
  end

  defp days_ago(days), do: NaiveDateTime.add(NaiveDateTime.utc_now(), -days, :day)
end
