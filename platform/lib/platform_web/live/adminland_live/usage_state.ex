defmodule PlatformWeb.AdminlandLive.UsageState do
  @moduledoc """
  What the usage pages are currently showing. All of it lives in the URL, so
  that every view can be shared and the browser's back button works; this
  module parses it, serializes it, and decides where drilling down leads.

  Anything unrecognized in a URL is ignored in favor of its default.
  """

  alias Platform.Accounts.User
  alias Platform.Projects.ProjectMembership
  alias Platform.Repo
  alias Platform.Statistics.Query

  import Ecto.Query, only: [from: 2]

  @ranges [
    {"7d", "7 days", 7},
    {"4w", "4 weeks", 28},
    {"12w", "12 weeks", 84},
    {"1y", "1 year", 364}
  ]
  @sorts ~w(label current prior change)a
  @dimensions ~w(activity project person role month source)a

  # Custom ranges are capped so that a mistyped year can't ask for millennia
  @max_days 3660

  defstruct metric: :contributions,
            split: :activity,
            range: "12w",
            from: nil,
            to: nil,
            filters: %{},
            include_api: true,
            compare: true,
            sort: :current,
            order: :desc

  def ranges, do: Enum.map(@ranges, fn {key, label, _days} -> {key, label} end)

  # ---- URLs ----

  def parse(params, today \\ Date.utc_today()) do
    {range, from, to} = parse_dates(params, today)

    %__MODULE__{
      metric: one_of(params["metric"], Query.metrics(), :contributions),
      split: one_of(params["split"], Query.splits(), :activity),
      range: range,
      from: from,
      to: to,
      filters: parse_filters(params),
      include_api: params["api"] != "0",
      compare: params["compare"] != "0",
      sort: one_of(params["sort"], @sorts, :current),
      order: one_of(params["order"], [:asc, :desc], :desc)
    }
    |> normalize()
  end

  @doc "The usage page, showing the given state."
  def path(%__MODULE__{} = state), do: build_path("/adminland/usage", state)

  @doc "A project's or person's own page, over the same dates."
  def project_path(state, id), do: build_path("/adminland/usage/project/#{id}", dates_only(state))

  def person_path(state, username) do
    build_path("/adminland/usage/user/#{URI.encode(username, &URI.char_unreserved?/1)}", %{
      dates_only(state)
      | include_api: true
    })
  end

  defp dates_only(state) do
    %__MODULE__{
      range: state.range,
      from: state.from,
      to: state.to,
      include_api: state.include_api
    }
  end

  defp build_path(base, state) do
    default = %__MODULE__{}

    fields =
      for field <- [:metric, :split, :range, :sort, :order],
          value = Map.fetch!(state, field),
          value != Map.fetch!(default, field),
          do: {field, value}

    dates = if state.range == "custom", do: [from: state.from, to: state.to], else: []

    filters =
      for dim <- @dimensions,
          values = state.filters[dim],
          do: {"f_#{dim}", Enum.join(values, ",")}

    toggles =
      if(state.include_api, do: [], else: [api: 0]) ++
        if state.compare, do: [], else: [compare: 0]

    case fields ++ dates ++ filters ++ toggles do
      [] -> base
      query -> base <> "?" <> URI.encode_query(query)
    end
  end

  defp parse_dates(%{"range" => "custom", "from" => from, "to" => to}, today) do
    with {:ok, from} <- Date.from_iso8601(from),
         {:ok, to} <- Date.from_iso8601(to) do
      to = Enum.min([to, today], Date)
      from = Enum.max([Enum.min([from, to], Date), Date.add(to, 1 - @max_days)], Date)
      {"custom", from, to}
    else
      _ -> parse_dates(%{}, today)
    end
  end

  defp parse_dates(params, today) do
    {key, _label, days} =
      List.keyfind(@ranges, params["range"], 0) ||
        List.keyfind(@ranges, %__MODULE__{}.range, 0)

    {key, Date.add(today, 1 - days), today}
  end

  defp parse_filters(params) do
    for dim <- @dimensions,
        raw = params["f_#{dim}"],
        is_binary(raw),
        values = raw |> String.split(",") |> Enum.map(&parse_filter(dim, &1)) |> Enum.uniq(),
        values = Enum.reject(values, &is_nil/1),
        values != [],
        into: %{},
        do: {dim, values}
  end

  defp parse_filter(:activity, value), do: one_of(value, Query.activities(), nil)
  defp parse_filter(:source, value), do: one_of(value, [:people, :api], nil)
  defp parse_filter(:role, value), do: one_of(value, roles() ++ [:none], nil)
  defp parse_filter(:month, value), do: if(value =~ ~r/^\d{4}-(0[1-9]|1[0-2])$/, do: value)
  defp parse_filter(:person, value), do: if(String.valid?(value) and value != "", do: value)

  defp parse_filter(:project, value) do
    case Ecto.UUID.cast(value) do
      {:ok, id} -> id
      :error -> nil
    end
  end

  defp one_of(value, allowed, default), do: Enum.find(allowed, default, &(to_string(&1) == value))

  def roles, do: Ecto.Enum.values(ProjectMembership, :role)

  # ---- Changing the question ----

  @doc "Applies changes, then fixes up anything that no longer makes sense."
  def change(%__MODULE__{} = state, changes), do: state |> struct!(changes) |> normalize()

  @doc "Whether two states differ in more than how the answer is presented."
  def same_question?(a, b), do: presentation_reset(a) == presentation_reset(b)

  defp presentation_reset(state), do: %{state | sort: nil, order: nil, compare: nil}

  def toggle_filter(%__MODULE__{} = state, dim, value) do
    values = Map.get(state.filters, dim, [])
    values = if value in values, do: List.delete(values, value), else: values ++ [value]
    change(state, filters: Map.put(state.filters, dim, values))
  end

  @doc "Parses a filter value from the page. Returns nil if it isn't one."
  def parse_filter_param(dim, value) do
    with dim when not is_nil(dim) <- one_of(dim, @dimensions, nil),
         value when not is_nil(value) <- parse_filter(dim, value),
         do: {dim, value}
  end

  defp normalize(state) do
    # These metrics already are a single activity
    filters =
      if state.metric in [:contributions, :active],
        do: state.filters,
        else: Map.delete(state.filters, :activity)

    state = %{state | filters: Map.reject(filters, fn {_dim, values} -> values == [] end)}
    allowed = splits_for(state.metric)

    cond do
      state.split in allowed -> state
      :project in allowed -> %{state | split: :project}
      true -> %{state | split: hd(allowed)}
    end
  end

  @doc "The splits that make sense for a metric."
  def splits_for(:signups), do: [:total]
  def splits_for(:active), do: Query.splits() -- [:person, :source]
  def splits_for(:contributions), do: Query.splits()
  def splits_for(_single_activity), do: Query.splits() -- [:activity]

  @doc """
  Where clicking one row of a breakdown leads: the page narrowed to that row,
  split by whatever is most useful to see next. Returns nil when there is
  nothing further to see.

  The key is one from `Platform.Statistics.breakdown/1`, except that people are
  identified by username.
  """
  def drill(%__MODULE__{split: :total}, _key), do: nil
  def drill(%__MODULE__{split: :project}, :none), do: nil

  def drill(%__MODULE__{split: :activity} = state, key) when key != :other do
    if state.metric == :contributions,
      do: narrow(state, [metric: key, filters: Map.delete(state.filters, :activity)], [:project]),
      else: narrow(state, [filters: Map.put(state.filters, :activity, [key])], [:project])
  end

  def drill(%__MODULE__{split: split} = state, :api) when split != :activity,
    do: narrow(state, [filters: Map.put(state.filters, :source, [:api])], [:project])

  def drill(%__MODULE__{split: split} = state, key) do
    next = if split in [:project, :role, :source, :month], do: [:person], else: [:project]
    narrow(state, [filters: Map.put(state.filters, split, [key])], next)
  end

  defp narrow(state, changes, preferred) do
    state = struct!(state, changes)

    split =
      Enum.find(preferred ++ [:project, :person, :activity, :total], fn split ->
        split in splits_for(state.metric) and length(state.filters[split] || []) != 1
      end)

    change(state, split: split)
  end

  # ---- Asking it ----

  def to_query(%__MODULE__{} = state) do
    %Query{
      metric: state.metric,
      split: state.split,
      from: state.from,
      to: state.to,
      include_api: state.include_api,
      filters: Map.replace_lazy(state.filters, :person, &user_ids/1)
    }
  end

  defp user_ids(usernames),
    do: Repo.all(from(u in User, where: u.username in ^usernames, select: u.id))
end
