defmodule Platform.Statistics.Query do
  @moduledoc """
  A question about usage: which metric, split how, over which dates, and
  narrowed to what. See `Platform.Statistics` for how it is answered.

  - `metric`: one of `metrics/0`.
  - `split`: what `Platform.Statistics.answer/1` divides it by; one of `splits/0`.
  - `from` and `to`: the first and last UTC dates to include.
  - `include_api`: whether updates made with API tokens count.
  - `filters`: a map from dimension to the list of values to keep. Dimensions
    combine with "and", values within one with "or". The dimensions are
    `:activity` (see `activities/0`), `:project` and `:person` (ids), `:role`
    (membership roles, or `:none` for people who aren't members), `:source`
    (`:people` or `:api`), and `:month` (sign-up month, as `"YYYY-MM"`). An
    activity filter only affects the `:contributions` and `:active` metrics;
    the others already are a single activity.
  """

  @enforce_keys [:from, :to]
  defstruct [:from, :to, metric: :contributions, split: :total, include_api: true, filters: %{}]

  @metrics [:contributions, :uploads, :edits, :comments, :incidents, :active, :signups]
  @splits [:total, :activity, :project, :person, :role, :month, :source]

  @types %{
    edits: [:update_attribute],
    uploads: [:upload_version],
    comments: [:comment],
    incidents: [:create],
    other: [:delete, :undelete, :add_project, :change_project, :remove_project]
  }
  @activities for {activity, types} <- @types, type <- types, into: %{}, do: {type, activity}

  def metrics, do: @metrics
  def splits, do: @splits

  @doc "The kinds of activity that updates are sorted into."
  def activities, do: [:edits, :uploads, :comments, :incidents, :other]

  @doc "The update types that make up an activity."
  def types(activity), do: Map.fetch!(@types, activity)

  @doc "The activity that an update type belongs to."
  def activity(type), do: Map.fetch!(@activities, type)

  @doc """
  The exact times a query covers, and how they are divided for charts.

  Returns the current period (`start` to `stop`), the equally long period right
  before it (`prior_start` to `prior_stop`), and the number of `buckets` of
  `bucket_days` days each. Stops are exclusive.

  A period that runs through today stops now, and so the prior period stops at
  the same time of day. Otherwise, a day that has barely begun would be compared
  with a whole one.
  """
  def window(%__MODULE__{from: from, to: to}, now \\ NaiveDateTime.utc_now()) do
    days = Date.diff(to, from) + 1

    bucket_days =
      cond do
        days <= 35 -> 1
        days <= 400 -> 7
        true -> 28
      end

    start = NaiveDateTime.new!(from, ~T[00:00:00])
    midnight = NaiveDateTime.new!(Date.add(to, 1), ~T[00:00:00])

    # Timestamps have second precision, so include the second in progress
    soon = now |> NaiveDateTime.truncate(:second) |> NaiveDateTime.add(1)
    stop = Enum.max([start, Enum.min([midnight, soon], NaiveDateTime)], NaiveDateTime)

    %{
      start: start,
      stop: stop,
      prior_start: NaiveDateTime.add(start, -days, :day),
      prior_stop: NaiveDateTime.add(stop, -days, :day),
      bucket_days: bucket_days,
      buckets: ceil(days / bucket_days)
    }
  end
end
