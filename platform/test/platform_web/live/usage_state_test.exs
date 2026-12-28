defmodule PlatformWeb.AdminlandLive.UsageStateTest do
  use ExUnit.Case, async: true

  alias PlatformWeb.AdminlandLive.UsageState

  @today ~D[2026-03-31]
  @project "0b5c1a52-6f0f-4d6a-9f0e-0d3a3c3f1f11"

  defp parse(params), do: UsageState.parse(params, @today)

  defp parse_path(path) do
    parse(path |> URI.parse() |> Map.get(:query) |> Kernel.||("") |> URI.decode_query())
  end

  test "the default view has a bare URL" do
    state = parse(%{})
    assert UsageState.path(state) == "/adminland/usage"
    assert {state.from, state.to} == {~D[2026-01-07], @today}
  end

  test "everything survives a trip through the URL" do
    state =
      parse(%{
        "metric" => "active",
        "split" => "role",
        "range" => "custom",
        "from" => "2026-01-01",
        "to" => "2026-02-01",
        "f_project" => @project,
        "f_person" => "one,two",
        "f_role" => "owner,none",
        "f_month" => "2025-12",
        "f_source" => "people",
        "f_activity" => "edits,other",
        "api" => "0",
        "compare" => "0",
        "sort" => "change",
        "order" => "asc"
      })

    assert map_size(state.filters) == 6
    assert state.filters.role == [:owner, :none]
    assert parse_path(UsageState.path(state)) == state
  end

  test "ignores what it doesn't understand" do
    junk = ~w(metric split range from to sort order f_project f_role f_month f_source f_activity)
    assert parse(Map.new(junk, &{&1, "nope"})) == parse(%{})
    assert parse(%{"f_project" => "", "f_person" => %{"a" => "b"}}) == parse(%{})
    assert parse(%{"range" => "custom", "from" => "2026-02-31", "to" => "x"}) == parse(%{})
  end

  test "keeps custom dates in order, in the past, and bounded" do
    dates = fn from, to ->
      state = parse(%{"range" => "custom", "from" => from, "to" => to})
      {state.from, state.to}
    end

    assert dates.("2026-03-01", "2027-01-01") == {~D[2026-03-01], @today}
    assert dates.("2026-03-05", "2026-03-01") == {~D[2026-03-01], ~D[2026-03-01]}
    {from, to} = dates.("0001-01-01", "2026-03-01")
    assert Date.diff(to, from) < 3660
  end

  test "drops splits and filters that don't fit the metric" do
    assert parse(%{"metric" => "uploads", "f_activity" => "edits"}).filters == %{}
    assert parse(%{"metric" => "uploads", "split" => "activity"}).split == :project
    assert parse(%{"metric" => "active", "split" => "person"}).split == :project
    assert parse(%{"metric" => "signups", "split" => "project"}).split == :total
  end

  test "drilling narrows to the row and moves on to another split" do
    state = parse(%{})

    uploads = UsageState.drill(state, :uploads)
    assert {uploads.metric, uploads.split} == {:uploads, :project}

    project = UsageState.drill(uploads, @project)
    assert {project.split, project.filters} == {:person, %{project: [@project]}}

    person = UsageState.drill(project, "someone")
    assert person.filters == %{project: [@project], person: ["someone"]}
    assert person.split == :total
    assert is_nil(UsageState.drill(person, "total"))

    api = UsageState.drill(parse(%{"split" => "person"}), :api)
    assert {api.split, api.filters} == {:project, %{source: [:api]}}

    other = UsageState.drill(state, :other)
    assert {other.metric, other.filters} == {:contributions, %{activity: [:other]}}

    assert is_nil(UsageState.drill(parse(%{"split" => "project"}), :none))
  end

  test "usernames are escaped in paths" do
    assert UsageState.person_path(parse(%{}), "a/b?c") == "/adminland/usage/user/a%2Fb%3Fc"
  end
end
