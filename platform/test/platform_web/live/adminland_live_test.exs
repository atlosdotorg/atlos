defmodule PlatformWeb.AdminlandLiveTest do
  use PlatformWeb.ConnCase, async: false

  import Phoenix.LiveViewTest

  setup %{conn: conn} do
    %{conn: log_in_user(conn, Platform.AccountsFixtures.admin_user_fixture())}
  end

  test "every Adminland route renders", %{conn: conn} do
    paths =
      for %{path: "/adminland" <> _ = path, verb: :get} <-
            Phoenix.Router.routes(PlatformWeb.Router),
          do: path

    assert "/adminland/users" in paths

    for path <- paths do
      assert {:ok, _view, html} = live(conn, path)
      assert html =~ "Adminland"
    end
  end

  test "the removed deleted incidents page is not found", %{conn: conn} do
    assert conn |> get("/adminland/deleted") |> response(404)
  end
end
