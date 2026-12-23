defmodule Platform.AuditedEditsTest do
  use Platform.DataCase, async: true

  import Platform.AccountsFixtures
  import Platform.MaterialFixtures

  alias Platform.Accounts
  alias Platform.Material
  alias Platform.Material.Attribute
  alias Platform.Notifications.Notification
  alias Platform.Projects
  alias Platform.Updates

  setup do
    media = media_fixture()
    # Only managers can edit tags
    editor = member_fixture(media, :manager)
    %{editor: editor, media: media}
  end

  defp member_fixture(media, role \\ :editor) do
    user = user_fixture()

    {:ok, _} =
      Projects.create_project_membership(%{
        project_id: media.project_id,
        username: user.username,
        role: role
      })

    user
  end

  defp edit_tags(media, user, tags, explanation \\ nil) do
    Material.update_media_attribute_audited(media, Attribute.get_attribute(:tags), user, %{
      "attr_tags" => tags,
      "explanation" => explanation
    })
  end

  defp notified_user_ids(update) do
    from(n in Notification, where: n.update_id == ^update.id, select: n.user_id)
    |> Repo.all()
    |> Enum.sort()
  end

  test "creates an update, and returns the media with its project and assignments", context do
    %{editor: editor, media: media} = context

    assert {:ok, updated} = edit_tags(media, editor, ["one"], "because")
    assert updated.attr_tags == ["one"]
    assert updated.project.id == media.project_id
    assert updated.attr_assignments == []

    assert [update] = Updates.get_updates_for_media(media)
    assert update.type == :update_attribute
    assert update.user_id == editor.id
    assert update.explanation == "because"
    assert update.search_metadata =~ editor.username
    assert update.search_metadata =~ media.slug
    assert Jason.decode!(update.old_value) == %{"_combined" => true, "attr_tags" => nil}
    assert Jason.decode!(update.new_value) == %{"_combined" => true, "attr_tags" => ["one"]}
  end

  test "works on the current version of the media", %{editor: editor, media: media} do
    {:ok, _} = edit_tags(media, editor, ["one"])
    # `media` still has no tags
    {:ok, _} = edit_tags(media, editor, ["two"])

    old_values =
      Updates.get_updates_for_media(media)
      |> Enum.map(&Jason.decode!(&1.old_value)["attr_tags"])
      |> MapSet.new()

    assert old_values == MapSet.new([nil, ["one"]])
  end

  test "adding a tag keeps the tags that others added", %{editor: editor, media: media} do
    {:ok, _} = edit_tags(media, editor, ["theirs"])

    # `media` still has no tags
    assert {:ok, updated} = Material.add_tag_audited(media, "ours", editor)
    assert updated.attr_tags == ["theirs", "ours"]

    # Adding it again doesn't do anything
    assert {:ok, updated} = Material.add_tag_audited(media, "ours", editor)
    assert updated.attr_tags == ["theirs", "ours"]
    assert length(Updates.get_updates_for_media(media)) == 2
  end

  test "adding a tag requires permission", %{media: media} do
    viewer = member_fixture(media, :viewer)

    assert {:error, %Ecto.Changeset{}} = Material.add_tag_audited(media, "ours", viewer)
    assert Updates.get_updates_for_media(media) == []
    assert Repo.get!(Material.Media, media.id).attr_tags == nil
  end

  test "subscribes the user on their first interaction only", %{editor: editor, media: media} do
    refute Material.get_subscription(media, editor)

    {:ok, _} = edit_tags(media, editor, ["one"])
    assert Material.get_subscription(media, editor)

    :ok = Material.unsubscribe_user(media, editor)
    {:ok, _} = edit_tags(media, editor, ["two"])
    refute Material.get_subscription(media, editor)
  end

  test "notifies subscribed members and tagged members, once each", context do
    %{editor: editor, media: media} = context

    subscriber = member_fixture(media)
    tagged = member_fixture(media)
    _uninvolved = member_fixture(media)
    outsider = user_fixture()

    for user <- [subscriber, outsider, editor], do: Material.subscribe_user(media, user)

    {:ok, _} =
      edit_tags(
        media,
        editor,
        ["one"],
        "[[@#{subscriber.username}]] [[@#{tagged.username}]] [[@#{outsider.username}]]"
      )

    assert [update] = Updates.get_updates_for_media(media)
    assert notified_user_ids(update) == Enum.sort([subscriber.id, tagged.id])

    assert [%Notification{type: :update, read: false} = notification | _] =
             Repo.all(from n in Notification, where: n.update_id == ^update.id)

    assert notification.media_id == media.id
    assert notification.inserted_at
  end

  test "notifies users who are assigned and unassigned", %{editor: editor, media: media} do
    [first, second] = [member_fixture(media), member_fixture(media)]

    for ids <- [[first.id], [second.id]] do
      {:ok, updated} =
        Material.update_media_attribute_audited(
          media,
          Attribute.get_attribute(:assignments),
          editor,
          %{"attr_assignments" => ids}
        )

      assert Enum.map(updated.attr_assignments, & &1.user_id) == ids
    end

    updates = Updates.get_updates_for_media(media)

    assert updates |> Enum.map(&notified_user_ids/1) |> Enum.sort() ==
             Enum.sort([[first.id], Enum.sort([first.id, second.id])])
  end

  test "doesn't change anything without permission", %{media: media} do
    viewer = member_fixture(media, :viewer)

    assert {:error, %Ecto.Changeset{}} = edit_tags(media, viewer, ["one"])
    assert Updates.get_updates_for_media(media) == []
    assert Repo.get!(Material.Media, media.id).attr_tags == nil
  end

  test "bot comments notify subscribers", %{editor: editor, media: media} do
    Material.subscribe_user(media, editor)
    {:ok, update} = Updates.post_bot_comment(media, "hello")

    assert update.search_metadata =~ Accounts.get_auto_account().username
    assert notified_user_ids(update) == [editor.id]
  end
end
