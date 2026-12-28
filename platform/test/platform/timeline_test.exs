defmodule Platform.TimelineTest do
  use Platform.DataCase, async: true

  import Platform.AccountsFixtures
  import Platform.MaterialFixtures
  import Platform.ProjectsFixtures

  alias Platform.Material
  alias Platform.Material.Media
  alias Platform.Material.MediaSearch
  alias Platform.Material.Timeline

  setup do
    user = user_fixture()
    project = project_fixture(%{}, owner: user)
    %{user: user, project: project}
  end

  defp incident(project, description, date, time \\ nil) do
    media_fixture(%{project_id: project.id, attr_description: description})
    |> Ecto.Changeset.change(attr_date: date, attr_time: time)
    |> Repo.update!()
  end

  describe "order_chronologically/1" do
    test "puts untimed incidents after timed ones, and undated incidents last", %{
      user: user,
      project: project
    } do
      incident(project, "undated incident", nil)
      incident(project, "later day", ~D[2022-03-06], ~T[01:00:00])
      incident(project, "untimed incident", ~D[2022-03-05])
      incident(project, "evening incident", ~D[2022-03-05], ~T[19:00:00])
      incident(project, "morning incident", ~D[2022-03-05], ~T[08:00:00])

      expected = [
        "morning incident",
        "evening incident",
        "untimed incident",
        "later day",
        "undated incident"
      ]

      query = Timeline.order_chronologically(Media)

      assert Material.query_media_paginated(query, for_user: user, limit: 51).entries
             |> Enum.map(& &1.attr_description) == expected

      # The map must number incidents in the same order as the feed
      slugs = Material.query_media_map_data(query, for_user: user) |> Enum.map(& &1.slug)
      assert Enum.map(slugs, &Repo.get_by!(Media, slug: &1).attr_description) == expected
    end
  end

  describe "count_by_date/2" do
    test "ignores the date filter but respects other filters", %{user: user, project: project} do
      incident(project, "shelling", ~D[2022-03-05])
      incident(project, "shelling", ~D[2022-03-05])
      incident(project, "shelling", ~D[2022-04-01])
      incident(project, "shelling", nil)
      incident(project, "a protest", ~D[2022-03-05])

      search =
        MediaSearch.changeset(%{
          "query" => "shelling",
          "attr_date_min" => "2022-04-01",
          "attr_date_max" => "2022-04-30"
        })

      assert Timeline.count_by_date(search, user) == %{
               ~D[2022-03-05] => 2,
               ~D[2022-04-01] => 1,
               nil => 1
             }
    end

    test "excludes incidents the user can't see", %{user: user, project: project} do
      incident(project, "visible incident", ~D[2022-03-05])
      incident(project_fixture(), "other project", ~D[2022-03-05])

      incident(project, "deleted incident", ~D[2022-03-05])
      |> Ecto.Changeset.change(deleted: true)
      |> Repo.update!()

      assert Timeline.count_by_date(MediaSearch.changeset(%{}), user) == %{~D[2022-03-05] => 1}
    end
  end

  describe "chart/3" do
    test "is nil without dated incidents" do
      assert Timeline.chart(%{}) == nil
      assert Timeline.chart(%{nil => 3}) == nil
    end

    test "uses a bar per day for short periods, including days without incidents" do
      chart = Timeline.chart(%{~D[2022-03-01] => 1, ~D[2022-03-20] => 4, nil => 9})

      assert length(chart.bars) == 20
      assert %{count: 1, height: 25.0, left: +0.0, width: 5.0} = hd(chart.bars)
      assert %{count: 0} = Enum.at(chart.bars, 1)
      assert %{count: 4, height: 100.0, left: 95.0} = List.last(chart.bars)
    end

    test "loses no incidents and stays readable as the period grows" do
      for days <- [0, 13, 119, 120, 800, 3000, 30_000, 700_000] do
        counts = %{~D[0100-02-10] => 2, Date.add(~D[0100-02-10], days) => 3}
        chart = Timeline.chart(counts)

        assert length(chart.bars) <= 130
        assert length(chart.ticks) <= 12
        assert chart.bars |> Enum.map(& &1.count) |> Enum.sum() == Enum.sum(Map.values(counts))

        # The bars cover the period without gaps or overlaps
        for [a, b] <- Enum.chunk_every(chart.bars, 2, 1, :discard) do
          assert Date.add(a.last, 1) == b.first
        end
      end
    end

    test "positions the selection, clipping it to the chart" do
      counts = %{~D[2022-03-01] => 1, ~D[2022-03-20] => 1}
      selection = fn min, max -> Timeline.chart(counts, min, max).selection end

      assert selection.(nil, nil) == nil
      assert selection.(~D[2022-03-01], ~D[2022-03-02]) == %{left: 0.0, width: 10.0}
      assert selection.(~D[2022-03-11], nil) == %{left: 50.0, width: 50.0}
      assert selection.(nil, ~D[2022-03-10]) == %{left: 0.0, width: 50.0}
      assert selection.(~D[2020-01-01], ~D[2030-01-01]) == %{left: 0.0, width: 100.0}
      assert selection.(~D[2023-01-01], ~D[2023-02-01]) == nil
      assert selection.(~D[2022-03-10], ~D[2022-03-05]) == nil
    end
  end
end
