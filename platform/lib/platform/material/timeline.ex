defmodule Platform.Material.Timeline do
  @moduledoc """
  Supports the timeline view of incidents: chronological ordering, per-day incident counts, and the
  layout of the date chart that sits above the feed.

  The chart doubles as a date filter. It does not hold any filter state of its own; it reads and
  writes the same `attr_date_min` and `attr_date_max` search parameters as the "Date" filter, so
  the two are always in agreement.
  """

  import Ecto.Query
  alias Platform.Accounts.User
  alias Platform.Material.Media
  alias Platform.Material.MediaSearch
  alias Platform.Repo

  # The shortest period the chart will display, so that a handful of days don't become giant bars
  @min_chart_days 14

  @doc """
  Orders the given query chronologically, replacing any existing order. Incidents without a time
  come after the timed incidents of the same day, and incidents without a date come last.
  """
  def order_chronologically(queryable) do
    queryable
    |> exclude(:order_by)
    # Our pagination library requires that each field be in its own `order_by`. Note that Postgres puts
    # nulls last when ascending.
    |> order_by([m], asc: m.attr_date)
    |> order_by([m], asc: m.attr_time)
    |> order_by([m], asc: m.inserted_at)
    |> order_by([m], asc: m.id)
  end

  @doc """
  Counts the incidents that match the search on each date, *ignoring* the search's date filter (so
  that the chart can show what lies outside of the selected dates). Incidents without a date are
  counted under the `nil` key.
  """
  def count_by_date(%Ecto.Changeset{} = search, %User{} = user) do
    {query, _pagination_opts} =
      search
      |> Ecto.Changeset.delete_change(:attr_date_min)
      |> Ecto.Changeset.delete_change(:attr_date_max)
      |> then(&MediaSearch.search_query(Media, &1, user))

    query
    |> MediaSearch.filter_viewable(user)
    |> exclude(:order_by)
    |> group_by([m], m.attr_date)
    |> select([m], {m.attr_date, count(m.id, :distinct)})
    |> Repo.all()
    |> Map.new()
  end

  @doc """
  Numbers incidents within their day, starting from one. Expects incidents (or anything with an `id`
  and `date`) in chronological order. Returns a map from ID to number.
  """
  def number_within_day(items) do
    items
    |> Enum.chunk_by(& &1.date)
    |> Enum.flat_map(fn day ->
      day |> Enum.with_index(1) |> Enum.map(fn {i, n} -> {i.id, n} end)
    end)
    |> Map.new()
  end

  @doc """
  Lays out the chart for the given counts (see `count_by_date/2`) and selected dates, either of which
  may be `nil`. Horizontal positions and sizes are percentages of the chart's width.

  Returns `nil` if there are no dated incidents.
  """
  def chart(counts, selected_min \\ nil, selected_max \\ nil) do
    counts = Map.delete(counts, nil)

    if Enum.empty?(counts) do
      nil
    else
      {first, last} = counts |> Map.keys() |> Enum.min_max_by(&Date.to_gregorian_days/1)
      last = Enum.max([last, Date.add(first, @min_chart_days - 1)], Date)
      unit = unit_for_span(Date.diff(last, first) + 1)

      buckets = buckets(first, last, unit)
      domain = {hd(buckets).first, List.last(buckets).last}

      totals =
        Enum.reduce(counts, %{}, fn {date, count}, acc ->
          Map.update(acc, bucket_start(date, unit), count, &(&1 + count))
        end)

      largest = totals |> Map.values() |> Enum.max()

      bars =
        Enum.map(buckets, fn bucket ->
          count = Map.get(totals, bucket.first, 0)

          bucket
          |> Map.merge(position(bucket.first, bucket.last, domain))
          |> Map.merge(%{
            count: count,
            height: percent(count, largest),
            label: label(bucket, unit)
          })
        end)

      %{
        first: elem(domain, 0),
        last: elem(domain, 1),
        bars: bars,
        ticks: ticks(domain, unit),
        selection: selection(selected_min, selected_max, domain)
      }
    end
  end

  # Aim for no more than ~120 bars, regardless of the span
  defp unit_for_span(days) when days <= 120, do: :day
  defp unit_for_span(days) when days <= 7 * 120, do: :week
  defp unit_for_span(days) when days <= 30 * 120, do: :month
  # Unusually long spans are most likely due to a typo in an incident's year
  defp unit_for_span(days), do: {:years, ceil(days / 365 / 100)}

  defp bucket_start(date, :day), do: date
  defp bucket_start(date, :week), do: Date.beginning_of_week(date)
  defp bucket_start(date, :month), do: Date.beginning_of_month(date)
  defp bucket_start(date, {:years, n}), do: Date.new!(Integer.floor_div(date.year, n) * n, 1, 1)

  defp next_bucket(date, :day), do: Date.add(date, 1)
  defp next_bucket(date, :week), do: Date.add(date, 7)
  defp next_bucket(date, :month), do: date |> Date.end_of_month() |> Date.add(1)
  defp next_bucket(date, {:years, n}), do: Date.new!(date.year + n, 1, 1)

  defp buckets(first, last, unit) do
    first
    |> bucket_start(unit)
    |> Stream.iterate(&next_bucket(&1, unit))
    |> Stream.take_while(&(Date.compare(&1, last) != :gt))
    |> Enum.map(&%{first: &1, last: Date.add(next_bucket(&1, unit), -1)})
  end

  defp label(%{first: first}, :day), do: Calendar.strftime(first, "%a %-d %b %Y")
  defp label(%{first: first}, :week), do: Calendar.strftime(first, "Week of %-d %b %Y")
  defp label(%{first: first}, :month), do: Calendar.strftime(first, "%B %Y")
  defp label(%{first: first}, {:years, 1}), do: "#{first.year}"
  defp label(%{first: first, last: last}, {:years, _}), do: "#{first.year} to #{last.year}"

  defp ticks({first, last} = domain, unit) do
    candidates =
      case unit do
        unit when unit in [:day, :week] ->
          first
          |> buckets(last, :month)
          |> Enum.map(fn %{first: d} ->
            {d, Calendar.strftime(d, if(d.month == 1, do: "%b %Y", else: "%b"))}
          end)

        _ ->
          first |> buckets(last, {:years, 1}) |> Enum.map(fn %{first: d} -> {d, "#{d.year}"} end)
      end

    # The start is always labeled in full; the rest are thinned out so that they don't collide
    thinned = Enum.take_every(candidates, ceil(length(candidates) / 10))

    start = %{label: Calendar.strftime(first, "%-d %b %Y"), left: 0.0}

    rest =
      thinned
      |> Enum.map(fn {date, label} ->
        %{label: label, left: percent(Date.diff(date, first), days_in(domain))}
      end)
      |> Enum.filter(&(&1.left > 12 and &1.left < 95))

    [start | rest]
  end

  defp selection(nil, nil, _domain), do: nil

  defp selection(selected_min, selected_max, {first, last} = domain) do
    from = Enum.max([selected_min || first, first], Date)
    to = Enum.min([selected_max || last, last], Date)

    if Date.compare(from, to) == :gt do
      # The selected dates lie entirely outside of the chart
      nil
    else
      position(from, to, domain)
    end
  end

  # Both dates are inclusive
  defp position(from, to, {first, _} = domain) do
    %{
      left: percent(Date.diff(from, first), days_in(domain)),
      width: percent(Date.diff(to, from) + 1, days_in(domain))
    }
  end

  defp days_in({first, last}), do: Date.diff(last, first) + 1

  defp percent(part, whole), do: Float.round(part / whole * 100, 3)
end
