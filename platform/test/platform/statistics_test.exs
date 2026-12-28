defmodule Platform.StatisticsTest do
  # Not async: some statistics are memoized in a cache shared by all tests
  use Platform.DataCase, async: false

  import Platform.AccountsFixtures
  import Platform.APIFixtures
  import Platform.MaterialFixtures
  import Platform.ProjectsFixtures

  alias Platform.Accounts
  alias Platform.Accounts.User
  alias Platform.Projects
  alias Platform.Statistics
  alias Platform.Statistics.Query
  alias Platform.Updates
  alias Platform.Updates.Update

  setup do
    Memoize.invalidate()
    :ok
  end

  defp query(fields \\ []) do
    today = Date.utc_today()
    struct!(%Query{from: Date.add(today, -13), to: today}, fields)
  end

  defp backdate!(record, days_ago) do
    time =
      NaiveDateTime.utc_now()
      |> NaiveDateTime.add(-days_ago, :day)
      |> NaiveDateTime.truncate(:second)

    {1, _} =
      record.__struct__
      |> where([r], r.id == ^record.id)
      |> Repo.update_all(set: [inserted_at: time])

    record
  end

  defp comment!(media, author, days_ago \\ 0) do
    {:ok, update} =
      Updates.change_from_comment(media, author, %{"explanation" => "A comment."})
      |> Updates.create_update_from_changeset()

    backdate!(update, days_ago)
  end

  # Updates of other types have many requirements that don't matter for counting
  defp activity!(media, author, type, days_ago \\ 0) do
    update = comment!(media, author, days_ago)
    {1, _} = Repo.update_all(where(Update, id: ^update.id), set: [type: type])
    update
  end

  defp project_with_media(owner, members \\ []) do
    project = project_fixture(%{}, owner: owner)

    for {user, role} <- members do
      {:ok, _} =
        Projects.create_project_membership(%{
          project_id: project.id,
          username: user.username,
          role: role
        })
    end

    {project, media_fixture(%{project_id: project.id})}
  end

  defp summary(query), do: Statistics.answer(query).metrics
  defp breakdown(query), do: Statistics.answer(query).rows

  defp by_key(rows), do: Map.new(rows, &{&1.key, &1})

  describe "Query.window/2" do
    test "a period running through today is compared up to the same time of day" do
      window =
        Query.window(%Query{from: ~D[2026-03-04], to: ~D[2026-03-10]}, ~N[2026-03-10 09:30:00.5])

      assert window.start == ~N[2026-03-04 00:00:00]
      assert window.stop == ~N[2026-03-10 09:30:01]
      assert window.prior_start == ~N[2026-02-25 00:00:00]
      assert window.prior_stop == ~N[2026-03-03 09:30:01]
      assert {window.buckets, window.bucket_days} == {7, 1}
    end

    test "a period in the past covers its last day entirely" do
      window =
        Query.window(%Query{from: ~D[2026-01-01], to: ~D[2026-03-25]}, ~N[2026-06-01 09:30:00])

      assert window.stop == ~N[2026-03-26 00:00:00]
      assert {window.buckets, window.bucket_days} == {12, 7}
    end
  end

  describe "answer/1 metrics" do
    test "counts each metric for the period and the one before" do
      user = user_fixture()
      other = user_fixture()
      {_, media} = project_with_media(user, [{other, :editor}])

      comment!(media, user)
      comment!(media, user, 3)
      activity!(media, other, :upload_version)
      activity!(media, user, :create, 13)
      activity!(media, user, :update_attribute, 20)
      comment!(media, user, 40)

      summary = summary(query())

      assert %{current: 4, prior: 1} = summary.contributions
      assert %{current: 2, prior: 0} = summary.comments
      assert %{current: 1, prior: 0} = summary.uploads
      assert %{current: 1, prior: 0} = summary.incidents
      assert %{current: 0, prior: 1} = summary.edits
      assert %{current: 2, prior: 1} = summary.active
      refute Map.has_key?(summary, :signups)
    end

    test "places activity in the right buckets" do
      user = user_fixture()
      {_, media} = project_with_media(user)

      comment!(media, user)
      comment!(media, user)
      comment!(media, user, 13)
      comment!(media, user, 14)

      %{contributions: contributions, active: active} = summary(query())

      assert contributions.buckets == [1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2]
      assert contributions.prior_buckets == [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1]
      # Active on two days, but still one person
      assert Enum.sum(active.buckets) == 2
      assert active.current == 1
    end

    test "never counts the bot" do
      user = user_fixture()
      {_, media} = project_with_media(user)

      comment!(media, user)
      {:ok, _} = Updates.post_bot_comment(media, "Beep.")

      summary = summary(query(metric: :signups))
      assert summary.contributions.current == 1
      assert summary.active.current == 1
      assert summary.signups.current == Repo.aggregate(User, :count) - 1

      for split <- [:person, :role, :month, :source, :project, :activity] do
        assert [%{current: 1}] = breakdown(query(split: split))
      end
    end

    test "counts API activity as contributions unless excluded, and never as a person" do
      user = user_fixture()
      {project, media} = project_with_media(user)
      token = api_token_fixture(%{project_id: project.id, permissions: [:read, :comment, :edit]})

      comment!(media, user)
      comment!(media, token)

      assert %{contributions: %{current: 2}, active: %{current: 1}} = summary(query())

      assert %{contributions: %{current: 1}, active: %{current: 1}} =
               summary(query(include_api: false))
    end

    test "counts sign-ups, narrowed by membership" do
      member = user_fixture()
      _outsider = user_fixture()
      earlier = user_fixture() |> backdate!(20)
      {project, _} = project_with_media(member, [{earlier, :viewer}])

      assert %{signups: %{current: 2, prior: 1}} = summary(query(metric: :signups))

      signups = fn filters ->
        %{signups: signups} = summary(query(metric: :signups, filters: filters))
        {signups.current, signups.prior}
      end

      assert signups.(%{project: [project.id]}) == {1, 1}
      assert signups.(%{project: [project.id], role: [:viewer]}) == {0, 1}
      assert signups.(%{source: [:api]}) == {0, 0}
    end
  end

  describe "answer/1 rows" do
    test "adds up to the summary for every split" do
      user = user_fixture()
      other = user_fixture() |> backdate!(100)
      {project, media} = project_with_media(user, [{other, :editor}])
      {_, other_media} = project_with_media(other)
      token = api_token_fixture(%{project_id: project.id, permissions: [:read, :comment, :edit]})

      comment!(media, user)
      comment!(media, other, 5)
      comment!(other_media, other, 20)
      comment!(media, token, 2)
      activity!(other_media, other, :delete)
      activity!(media, user, :upload_version, 15)

      for metric <- [:contributions, :comments, :uploads],
          split <- [:activity, :project, :person, :role, :month, :source] do
        query = query(metric: metric, split: split)
        total = summary(query)[metric]
        rows = breakdown(query)

        assert rows |> Enum.map(& &1.current) |> Enum.sum() == total.current
        assert rows |> Enum.map(& &1.prior) |> Enum.sum() == total.prior
        assert rows |> Enum.map(& &1.buckets) |> Enum.zip_with(&Enum.sum/1) == total.buckets
      end
    end

    test "identifies rows by what they were split by" do
      owner = user_fixture()
      editor = user_fixture() |> backdate!(400)
      {project, media} = project_with_media(owner, [{editor, :editor}])
      token = api_token_fixture(%{project_id: project.id, permissions: [:read, :comment, :edit]})

      comment!(media, owner)
      comment!(media, editor)
      activity!(media, editor, :change_project)
      comment!(media, token)

      keys = fn split ->
        query(split: split) |> breakdown() |> Map.new(&{&1.key, &1.current})
      end

      month = Calendar.strftime(Date.add(Date.utc_today(), -400), "%Y-%m")

      assert keys.(:activity) == %{comments: 3, other: 1}
      assert keys.(:project) == %{project.id => 4}
      assert keys.(:person) == %{owner.id => 1, editor.id => 2, :api => 1}
      assert keys.(:role) == %{owner: 1, editor: 2, api: 1}
      assert %{^month => 2, :api => 1} = keys.(:month)
      assert keys.(:source) == %{people: 3, api: 1}
    end

    test "keeps the activity of people who have since left a project" do
      owner = user_fixture()
      former = user_fixture()
      {project, media} = project_with_media(owner, [{former, :editor}])
      comment!(media, former)

      former
      |> Projects.get_project_membership_by_user_and_project(project)
      |> Projects.delete_project_membership()

      assert [%{key: :none, current: 1}] = breakdown(query(split: :role))

      assert [%{current: 1}] = breakdown(query(split: :person, filters: %{role: [:none]}))

      assert [] = breakdown(query(split: :person, filters: %{role: [:owner]}))
    end

    test "active people can be in several rows but count once in the total" do
      user = user_fixture()
      {project, media} = project_with_media(user)
      {other_project, other_media} = project_with_media(user)

      comment!(media, user)
      comment!(media, user, 1)
      comment!(other_media, user)

      query = query(metric: :active, split: :project)
      rows = query |> breakdown() |> by_key()

      assert summary(query).active.current == 1
      assert rows[project.id].current == 1
      assert Enum.sum(rows[project.id].buckets) == 2
      assert rows[other_project.id].current == 1
    end

    test "one person's various other changes make them one active person" do
      user = user_fixture()
      {_, media} = project_with_media(user)
      activity!(media, user, :delete)
      activity!(media, user, :undelete)
      activity!(media, user, :change_project)

      assert [%{key: :other, current: 3}] = breakdown(query(split: :activity))
      assert [%{key: :other} = row] = breakdown(query(metric: :active, split: :activity))
      assert row.current == 1
      assert Enum.sum(row.buckets) == 1
    end

    test "leaves out values without any of the metric" do
      user = user_fixture()
      {project, media} = project_with_media(user)
      {_, other_media} = project_with_media(user)
      activity!(media, user, :upload_version)
      comment!(other_media, user)

      assert [%{key: key}] = breakdown(query(metric: :uploads, split: :project))
      assert key == project.id
    end

    test "filters combine" do
      user = user_fixture()
      other = user_fixture()
      {project, media} = project_with_media(user, [{other, :editor}])
      {other_project, other_media} = project_with_media(user)

      comment!(media, user)
      comment!(media, other)
      comment!(other_media, user)
      activity!(media, user, :upload_version)

      count = fn filters ->
        query = query(split: :person, filters: filters)
        total = summary(query).contributions.current
        assert total == breakdown(query) |> Enum.map(& &1.current) |> Enum.sum()
        total
      end

      assert count.(%{project: [project.id]}) == 3
      assert count.(%{project: [project.id, other_project.id]}) == 4
      assert count.(%{project: [project.id], person: [user.id]}) == 2
      assert count.(%{project: [project.id], person: [user.id], activity: [:uploads]}) == 1
      assert count.(%{role: [:editor]}) == 1
      assert count.(%{person: []}) == 0
    end
  end

  describe "project_members/2 and user_projects/2" do
    test "count each member's own activity in the project" do
      owner = user_fixture()
      quiet = user_fixture()
      {project, media} = project_with_media(owner, [{quiet, :viewer}])
      {other_project, other_media} = project_with_media(owner)

      comment!(media, owner)
      comment!(media, owner, 20)
      comment!(media, owner, 100)
      comment!(other_media, owner)

      assert [first, second] = Statistics.project_members(project.id, query())
      assert %{lifetime: 0, last_active_at: nil} = first
      assert first.user.id == quiet.id
      assert %{current: 1, prior: 1, lifetime: 3} = second
      assert second.membership.role == :owner

      rows = owner.id |> Statistics.user_projects(query()) |> Map.new(&{&1.project.id, &1})
      assert %{current: 1, prior: 1, lifetime: 3} = rows[project.id]
      assert %{current: 1, prior: 0, lifetime: 1} = rows[other_project.id]
    end
  end

  test "last_contributed_at/1 includes projects the person has left" do
    owner = user_fixture()
    former = user_fixture()
    {project, media} = project_with_media(owner, [{former, :editor}])
    assert is_nil(Statistics.last_contributed_at(former.id))

    comment!(media, former)

    former
    |> Projects.get_project_membership_by_user_and_project(project)
    |> Projects.delete_project_membership()

    assert %NaiveDateTime{} = Statistics.last_contributed_at(former.id)
  end

  test "recent_activity/1 counts the bot's updates but not the bot" do
    user = user_fixture()
    {project, media} = project_with_media(user)
    comment!(media, user)
    comment!(media, user, 30)
    {:ok, _} = Updates.post_bot_comment(media, "Beep.")

    assert %{updates: 2, users: 1, incidents: 1, projects: 1} = Statistics.recent_activity(14)
    assert [%{id: id}] = Statistics.recently_active_projects(14)
    assert id == project.id
  end

  describe "Accounts.touch_last_seen/1" do
    test "records at most once an hour, without touching updated_at" do
      user = user_fixture()
      assert is_nil(user.last_seen_at)

      seen = Accounts.touch_last_seen(user)
      stored = Repo.get!(User, user.id)
      assert stored.last_seen_at == seen.last_seen_at
      assert stored.updated_at == user.updated_at

      assert Accounts.touch_last_seen(stored) == stored

      earlier = NaiveDateTime.add(stored.last_seen_at, -2, :hour)
      later = Accounts.touch_last_seen(%{stored | last_seen_at: earlier})
      assert NaiveDateTime.compare(later.last_seen_at, earlier) == :gt
    end

    test "does nothing for visitors" do
      assert is_nil(Accounts.touch_last_seen(nil))
    end
  end
end
