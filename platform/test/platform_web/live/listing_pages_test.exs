defmodule PlatformWeb.ListingPagesTest do
  use PlatformWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Platform.AccountsFixtures
  import Platform.MaterialFixtures
  import Platform.ProjectsFixtures

  alias Platform.Material
  alias Platform.Updates

  setup :register_and_log_in_user

  setup %{user: user} do
    project = project_fixture(%{name: "Listed"}, owner: user)

    [media, other] =
      for description <- ["the first incident", "the second incident"] do
        media_fixture(%{project_id: project.id, attr_description: description})
      end

    %{project: project, media: media, other: other}
  end

  test "incident card shows the incident", %{conn: conn, media: media} do
    html = conn |> get("/incidents/#{media.slug}/card") |> html_response(200)
    assert html =~ "the first incident"
  end

  test "incident page shows removed versions only to managers", context do
    %{conn: conn, media: media} = context

    for {url, visibility} <- [
          {"https://a.example.com", :visible},
          {"https://b.example.com", :removed}
        ] do
      {:ok, version} = Material.create_media_version(media, %{source_url: url})
      {:ok, _} = Material.update_media_version(version, %{visibility: visibility})
    end

    {:ok, _view, html} = live(conn, "/incidents/#{media.slug}")
    assert html =~ "a.example.com"
    assert html =~ "b.example.com"

    editor = user_fixture()

    project_membership_fixture(%{
      project_id: media.project_id,
      username: editor.username,
      role: :editor
    })

    {:ok, _view, html} = build_conn() |> log_in_user(editor) |> live("/incidents/#{media.slug}")
    assert html =~ "a.example.com"
    refute html =~ "b.example.com"
  end

  test "project queue groups incidents by status", context do
    %{conn: conn, project: project, media: media, other: other} = context

    other |> Ecto.Changeset.change(attr_status: "Help Needed") |> Platform.Repo.update!()

    {:ok, _view, html} = live(conn, "/projects/#{project.id}/queue")

    [_, to_do, in_progress, help_needed, _review] =
      html |> Floki.parse_document!() |> Floki.find("section.gap-16 > div") |> then(&[nil | &1])

    assert Floki.text(to_do) =~ media.attr_description
    refute Floki.text(to_do) =~ other.attr_description
    assert Floki.text(in_progress) =~ "No incidents"
    assert Floki.text(help_needed) =~ other.attr_description
  end

  test "subscriptions on profiles can be toggled", context do
    %{conn: conn, user: user, media: media, other: other} = context
    {:ok, _} = Material.subscribe_user(media, user)
    {:ok, _} = Material.subscribe_user(other, user)

    {:ok, view, html} = live(conn, "/profile/#{user.username}/subscriptions")
    assert html =~ "the first incident"
    assert html =~ "the second incident"

    assert length(Regex.scan(~r/phx-click="unsubscribe"/, html)) == 2

    [target | _] =
      html |> Floki.parse_document!() |> Floki.attribute("[phx-click=unsubscribe]", "phx-target")

    view |> element(~s([phx-click="unsubscribe"][phx-target="#{target}"])) |> render_click()
    assert length(Regex.scan(~r/phx-click="unsubscribe"/, render(view))) == 1
  end

  test "subscriptions are loaded for several incidents at once", context do
    %{user: user, media: media, other: other} = context
    {:ok, subscription} = Material.subscribe_user(media, user)
    {:ok, _} = Material.subscribe_user(media, user_fixture())

    ids = [media.id, other.id]

    assert %{media.id => subscription.id} ==
             ids |> Material.get_subscriptions(user) |> Map.new(fn {k, v} -> {k, v.id} end)

    assert Material.count_subscriptions(ids) == %{media.id => 2}
  end

  test "profiles only show the activity chart to admins", %{conn: conn, user: user} do
    {:ok, _view, html} = live(conn, "/profile/#{user.username}")
    refute html =~ "activity-indicator"

    admin = admin_user_fixture()
    conn = build_conn() |> log_in_user(admin)
    {:ok, _view, html} = live(conn, "/profile/#{user.username}/admin")
    assert html =~ "activity-indicator"
    assert html =~ "vega-lite"
  end

  test "admin activity page summarizes recent activity", context do
    %{user: user, project: project, media: media, other: other} = context

    old = media_fixture(%{project_id: project_fixture(%{name: "Dormant"}).id})

    for {item, author} <- [{media, user}, {media, user}, {other, user}] do
      {:ok, _} =
        item
        |> Updates.change_from_comment(author, %{"explanation" => "a comment"})
        |> Updates.create_update_from_changeset()
    end

    {:ok, old_update} = Updates.post_bot_comment(old, "an old comment")

    old_update
    |> Ecto.Changeset.change(inserted_at: ~N[2020-01-01 00:00:00])
    |> Platform.Repo.update!()

    after_date = NaiveDateTime.add(NaiveDateTime.utc_now(), -14, :day)
    project_id = project.id

    assert %{updates: 3, users: 1, incidents: 2, projects: [%{id: ^project_id}]} =
             Updates.activity_statistics(after_date)

    # Updates without a user count as one more user
    {:ok, _} =
      media
      |> Updates.post_comment_from_api_token(
        %{
          Platform.APIFixtures.api_token_fixture(%{project_id: project.id})
          | permissions: [:read, :comment]
        },
        "from the API"
      )

    assert %{updates: 4, users: 2, incidents: 2} = Updates.activity_statistics(after_date)

    {:ok, _view, html} =
      build_conn() |> log_in_user(admin_user_fixture()) |> live("/adminland/activity")

    assert html =~ "Listed"
    assert html =~ "a comment"
  end

  test "activity statistics are empty without any updates" do
    assert Updates.activity_statistics(~N[2100-01-01 00:00:00]) ==
             %{updates: 0, users: 0, incidents: 0, projects: []}
  end
end
