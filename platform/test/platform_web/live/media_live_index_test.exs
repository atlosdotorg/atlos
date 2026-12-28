defmodule PlatformWeb.MediaLive.IndexTest do
  use PlatformWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  setup :register_and_log_in_user

  # When the socket reconnects, the LiveView 0.20.17 client replays every form that has a
  # `phx-change`, unless it sets `phx-auto-recover="ignore"`. That breaks both forms on this page:
  #
  #   * The search form's `phx-change` is a JS command, which the client sends verbatim as the
  #     event name, crashing the view.
  #   * The global search form targets a component, which the client fails to find. The reconnect
  #     then never completes, and the page stops updating.
  for display <- ["map", "cards", "table"] do
    test "no form is replayed on reconnect (#{display})", %{conn: conn} do
      {:ok, _view, html} = live(conn, "/incidents?display=#{unquote(display)}&page=2")

      forms = html |> Floki.parse_document!() |> Floki.find("form[phx-change]")

      assert forms |> Floki.attribute("id") |> Enum.sort() == ["globalsearch-form", "search-form"]
      assert Floki.attribute(forms, "phx-auto-recover") == ["ignore", "ignore"]
    end
  end

  test "changing the search form still updates the search", %{conn: conn} do
    {:ok, view, _html} = live(conn, "/incidents?display=cards&page=2")

    view |> form("#search-form", search: %{query: "bridge"}) |> render_change()

    params = view |> assert_patch() |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query()
    assert params["query"] == "bridge"
    refute Map.has_key?(params, "page")
  end
end
