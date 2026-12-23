defmodule PlatformWeb.MediaLive.IndexTest do
  use PlatformWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Platform.MaterialFixtures

  alias Platform.Material

  setup :register_and_log_in_user

  setup %{user: user} do
    media = media_fixture(%{attr_description: "a plain description"}, for_user: user)

    other = media_fixture(%{attr_description: "with **bold** text", project_id: media.project_id})

    %{media: media, other: other}
  end

  test "table view shows each incident, and updates the row that was edited", context do
    %{conn: conn, media: media, other: other} = context

    {:ok, view, _html} = live(conn, "/incidents?display=table&project_id=#{media.project_id}")

    assert has_element?(view, "#table-row-#{media.slug}-description" |> escape(), "a plain")
    assert has_element?(view, "#table-row-#{other.slug}-description strong" |> escape(), "bold")

    {:ok, updated} = Material.update_media(media, %{attr_description: "an edited description"})
    send(view.pid, {:end_attribute_edit, updated})

    assert has_element?(view, "#table-row-#{media.slug}-description" |> escape(), "an edited")
    assert has_element?(view, "#table-row-#{other.slug}-description strong" |> escape(), "bold")
  end

  test "opens the editor when a cell in the table is clicked", %{conn: conn, media: media} do
    {:ok, view, _html} = live(conn, "/incidents?display=table&project_id=#{media.project_id}")

    refute has_element?(view, "#attr_description-attribute-form")

    view
    |> element("#table-row-#{media.slug}-description" |> escape())
    |> render_click()

    assert has_element?(view, "#attr_description-attribute-form", "a plain description")
  end

  # Slugs in fixtures contain a space
  defp escape(selector), do: String.replace(selector, "some slug", "some\\ slug")
end
